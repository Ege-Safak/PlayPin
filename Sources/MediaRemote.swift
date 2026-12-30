import Foundation

typealias ReceivePlayers = @MainActor @Sendable ([Playback]?) -> Void
typealias CommandCompletion = @MainActor @Sendable (PlaybackFailure?) -> Void

@MainActor
protocol PlaybackRemote {
    // Deliver snapshots asynchronously, ending with nil. Return a cancellation
    // function so callers need no knowledge of pipes or subprocesses.
    func stream(receive: @escaping ReceivePlayers) throws -> () -> Void
    func send(_ command: MediaCommand, for state: Playback, completion: @escaping CommandCompletion)
}

extension MediaCommand {
    func arguments(for target: String? = nil) -> [String]? {
        guard target?.isEmpty != true else { return nil }
        let prefix = ["command", target ?? ""]
        switch self {
        case .send(let action):
            return prefix + [String(action.rawValue)]
        case .seek(let seconds):
            guard seconds >= 0, let micros = Int64(exactly: (seconds * 1_000_000).rounded()),
                  micros < 1_000_000_000_000_000 else { return nil }
            return prefix + [String(Self.seekID), String(micros)]
        }
    }
}

struct MediaRemote: PlaybackRemote, Sendable {
    private let contents: NSURL

    init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        // Resolve the bundle's current path for each process, even after a Finder move.
        self.contents = CFURLCreateFileReferenceURL(nil, contents as CFURL, nil)?.takeRetainedValue() as NSURL?
            ?? contents as NSURL
    }

    nonisolated private func run(_ args: [String], output: Pipe? = nil) throws -> Process {
        guard let folder = contents.filePathURL else { throw PlaybackFailure.unavailable }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        task.arguments = [folder.appendingPathComponent("Resources/mediaremote-adapter.pl").path,
                          folder.appendingPathComponent("Frameworks/MediaRemoteAdapter.framework").path] + args
        task.standardOutput = output
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        return task
    }

    // Read complete chunks off the main thread. Artwork can span many pipe reads.
    func stream(receive: @escaping ReceivePlayers) throws -> () -> Void {
        let pipe = Pipe()
        let task = try run(["players"], output: pipe)
        DispatchQueue.global(qos: .userInitiated).async {
            var stream = PlaybackStream()
            let handle = pipe.fileHandleForReading
            // read(upToCount:) can wait for a full buffer on a pipe and
            // leave the end of a JSON line pending until the next event.
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                // Drain temporary metadata and base64 strings between reads.
                let updates = autoreleasepool { stream.read(data) }
                for state in updates {
                    DispatchQueue.main.async { receive(state) }
                }
            }
            DispatchQueue.main.async { receive(nil) }
        }
        return { if task.isRunning { task.terminate() } }
    }

    private static let controls = DispatchQueue(label: "PlayPin.controls", qos: .userInitiated)
    func send(_ command: MediaCommand, for state: Playback, completion: @escaping CommandCompletion) {
        Self.controls.async {
            do {
                switch state.route {
                case .appleEvents(let control):
                    try control.perform(command, state: state)
                case .mediaRemote(let target):
                    guard let args = command.arguments(for: target) else { throw PlaybackFailure.unavailable }
                    let task = try run(args)
                    task.waitUntilExit()
                    guard task.terminationStatus == 0 else { throw PlaybackFailure.unavailable }
                case nil:
                    throw PlaybackFailure.unavailable
                }
                DispatchQueue.main.async { completion(nil) }
            } catch {
                let failure: PlaybackFailure = (error as NSError).code == -1743
                    ? .automationDenied : (error as? PlaybackFailure ?? .unavailable)
                DispatchQueue.main.async { completion(failure) }
            }
        }
    }
}
