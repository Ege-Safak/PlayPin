import AppKit

@MainActor
enum RemoteTests {
    private static func waitForResponse(_ ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !ready() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    static func liveRead() throws {
        let folder = ProcessInfo.processInfo.environment["PLAYPIN_BUILD_DIR"] ?? "."
        let remote = MediaRemote(contents: URL(fileURLWithPath: folder).appendingPathComponent("PlayPin.app/Contents"))
        let start = Date()
        var received = false
        var hasArtwork = false
        var hasPlayer = false
        let cancel = try remote.stream { value in
            guard let players = value else { return }
            let value = players.first ?? Playback()
            received = true
            hasPlayer = value.hasPlayer
            hasArtwork = value.artwork.flatMap { NSImage(data: $0) } != nil
            let position = value.position(at: Date().timeIntervalSince1970)
            precondition(position >= 0 && (value.duration == 0 || position <= value.duration))
            print("Response \(Int(Date().timeIntervalSince(start) * 1000)) ms, session \(hasPlayer), artwork \(hasArtwork), title \(!value.title.isEmpty), seek \(value.canSeek)")
        }
        waitForResponse { received && (!hasPlayer || hasArtwork) }
        cancel()
        precondition(received, "No stream response from the bundled adapter")
        try movedReader(in: folder)
    }

    private static func movedReader(in folder: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let copy = root.appendingPathComponent("PlayPin.app")
        try files.copyItem(at: URL(fileURLWithPath: folder).appendingPathComponent("PlayPin.app"), to: copy)
        let remote = MediaRemote(contents: copy.appendingPathComponent("Contents"))
        try files.moveItem(at: copy, to: root.appendingPathComponent("Moved.app"))
        var received: Bool?
        let cancel = try remote.stream { received = $0 != nil }
        defer { cancel() }
        waitForResponse { received != nil }
        precondition(received == true, "Moving PlayPin broke the helper path")
        print("Helper launch after moving the app passed.")
    }

    private static func launchPlayer(_ number: Int) throws -> (Process, FileHandle) {
        let name = "PlayPinTest\(number)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ".build/\(name).app/Contents/MacOS/\(name)")
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        return (process, pipe.fileHandleForReading)
    }

    static func routing() throws {
        let (first, output) = try launchPlayer(1)
        defer { if first.isRunning { first.terminate() } }
        let (second, other) = try launchPlayer(2)
        defer { if second.isRunning { second.terminate() } }

        let remote = MediaRemote(contents: URL(fileURLWithPath: ".build/Routing"))
        var active: Playback?
        var inactive: Playback?
        let cancel = try remote.stream { players in
            // Match both the PID and command target. Never address the user's media.
            func matches(_ state: Playback, _ process: Process) -> Bool {
                state.pid == process.processIdentifier &&
                    state.target?.hasPrefix("\(process.processIdentifier):") == true
            }
            active = players?.first { $0.primary && matches($0, first) }
            inactive = players?.first { $0.background && matches($0, second) }
        }
        waitForResponse { active != nil && inactive != nil }
        precondition(second.isRunning && inactive?.title == "PlayPin test")
        let changedAt = ContinuousClock.now
        let sent = kill(second.processIdentifier, SIGUSR1)
        precondition(sent == 0)
        waitForResponse { inactive?.title == "PlayPin next" }
        precondition(inactive?.title == "PlayPin next" && active?.title == "PlayPin test")
        print("Background-only queue change received in \(changedAt.duration(to: .now)).")
        cancel()
        guard let active, let inactive else { fatalError("Expected two registered test players") }

        func send(_ command: MediaCommand, to state: Playback, expecting line: String?) {
            precondition(first.isRunning && second.isRunning && state.target != nil)
            var success: Bool?
            remote.send(command, for: state) { success = $0 == nil }
            waitForResponse { success != nil }
            precondition(success == (line != nil), "Unexpected result for \(command)")
            var pipes = [output, other].map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
            let count = poll(&pipes, 2, line == nil ? 100 : 1000)
            guard let line else { precondition(count == 0); return }
            let index = state.pid == first.processIdentifier ? 0 : 1
            precondition(count == 1 && pipes[index].revents == POLLIN, "Unexpected command recipient for \(command)")
            precondition(String(decoding: [output, other][index].availableData, as: UTF8.self) == line + "\n")
        }

        var stale = active
        stale.target = "\(second.processIdentifier):\(active.appID!):"
        send(.send(.previous), to: stale, expecting: nil)
        send(.send(.next), to: active, expecting: "next")
        if inactive.selectable {
            precondition(inactive.canControl && inactive.canSeek && inactive.appControl == nil)
            send(.send(.previous), to: inactive, expecting: "previous")
            send(.send(.toggle), to: inactive, expecting: "play/pause")
            send(.seek(32.5), to: inactive, expecting: "seek 32.50")
            var restored = false
            let stop = try remote.stream { players in
                restored = players?.first(where: \.primary)?.target == active.target
            }
            waitForResponse { restored }
            stop()
            precondition(restored, "System selection was left pinned to the background card")
            print("Background transport, seek and release of temporary selection passed.")
        }
        send(.send(.toggle), to: active, expecting: "play/pause")
        send(.seek(57.25), to: active, expecting: "seek 57.25")
        print("Stale target rejection and active test player transport and seek passed.")
    }
}
