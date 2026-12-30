import Foundation

enum PlaybackTests {
    static func run() throws {
        try BackgroundTests.run()
        checkBridge()
        checkBuffering()
        checkStream()
        checkCommands()
        checkRoutes()
        print("Playback, streaming, command routing and clock tests passed.")
    }

    static func checkBridge() {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        precondition(data.split(separator: 10).count == 6, "Duplicate or missing bridge update")
        var stream = PlaybackStream()
        // Force splits inside UTF-8 characters, artwork and line endings.
        let updates = data.flatMap { stream.read(Data([$0]), at: 102) }
        precondition(updates.count == 6)
        let legacy = updates[0][0]
        precondition(legacy.pid == 101 && legacy.title == "Episode 🎵" && legacy.artist.isEmpty)
        precondition(legacy.duration == 90.5 && legacy.position(at: 102) == 15.25)
        precondition(legacy.artwork == Data("cover".utf8) && !legacy.artworkPending)
        precondition(updates[1][0].artworkPending)
        precondition(updates[1][0].artwork == nil && updates[1][0].position(at: 110) == 15.25)
        precondition(updates[2].isEmpty && updates[5].isEmpty)
        precondition(updates[3][0].primary && updates[3][0].artwork == Data("new".utf8))
        precondition(updates[4][0].playing && updates[4][0].artwork == updates[3][0].artwork)
        precondition(updates[4][0].position(at: 104) == 15.25)
    }

    static func checkStream() {
        var stream = PlaybackStream()
        let first = Data("""
        [{"target":"","primary":true,"pid":101,"appID":"player","title":"A","artist":"B","playing":true,"duration":146,"elapsed":60,"timestamp":96,"artwork":"AQID","commands":[0,1,5,24]}]
        \n
        """.utf8)
        precondition(stream.read(first.prefix(15)).isEmpty)
        let snapshot = stream.read(first.dropFirst(15), at: 100)[0][0]
        precondition(snapshot.position(at: 100) == 64 && snapshot.position(at: 250) == 146)
        precondition(snapshot.artwork == Data([1,2,3]) && snapshot.target == nil)
        precondition(snapshot.skipButton(forward: true).command == .send(.forward15))
        precondition(snapshot.skipButton(forward: false).command == .send(.previous))
        precondition(snapshot.toggleAction == .pause && snapshot.canSeek)
        precondition(snapshot.endLabel(position: 64, showTotal: false) == "−1:22")
        precondition(snapshot.endLabel(position: 64, showTotal: true) == "2:26")
        let changes = Data("""
        [{"target":"","primary":true,"pid":101,"appID":"player","title":"A","artist":"B","playing":false,"duration":146,"elapsed":60,"timestamp":96,"commands":[0]}]
        [{"target":"","primary":true,"title":"Live","playing":true,"duration":1e15,"commands":[2,12,13]}]
        [{"target":"","primary":true,"title":"No controls","playing":true,"duration":30,"commands":[]}]
        \n
        """.utf8)
        let values = stream.read(changes, at: 102).flatMap { $0 }
        precondition(values.count == 3)
        precondition(values[0].position(at: 120) == 66 && values[0].toggleAction == .play)
        precondition(values[0].artwork == nil && values[0].artist == "B")
        precondition(values[1].toggleAction == .toggle)
        precondition(values[1].skipButton(forward: true).command == .send(.forward15))
        precondition(values[1].skipButton(forward: false).command == .send(.back15))
        precondition(!values[1].canSeek && values[1].artist == "" && values[1].duration == 0)
        precondition(!values[2].canSeek && values[2].skipButton(forward: true).command == nil)
        let multi = Data("""
        [{"target":"a","primary":true,"playing":false,"title":"A","artwork":"AQID"},{"target":"b","primary":false,"playing":false,"title":"B"}]
        [{"target":"b","primary":true,"playing":false,"title":"B"},{"target":"a","primary":false,"playing":true,"title":"A","keepArtwork":true}]
        []
        \n
        """.utf8)
        let items = stream.read(multi)
        precondition(items.count == 3 && items[0].count == 2 && items[2].isEmpty)
        precondition(items[0][0].primary && !items[0][1].canControl)
        precondition(items[1][1].artwork == Data([1,2,3]) && items[1][0].artwork == nil)
        let malformed = Data("invalid\n{}\n[{\"playing\":true}]\n[]\n".utf8)
        precondition(stream.read(malformed).map(\.count) == [0])
    }

    static func checkCommands() {
        let idle = Playback().toggleButton
        precondition(idle.symbol == "play.fill" && idle.label == "Play" && idle.command == .send(.toggle))
        precondition(Playback(title: "Paused").toggleButton.symbol == "play.fill")
        precondition(Playback(title: "Playing", playing: true).toggleButton.symbol == "pause.fill")
        precondition(Playback.clock(64.9) == "1:04")
        precondition(Playback.clock(3_601) == "1:00:01")
        precondition(Playback.clock(-1) == "0:00")
        precondition(MediaCommand.seek(64.12345).arguments() == ["command", "", "24", "64123450"])
        precondition(MediaCommand.send(.toggle).arguments() == ["command", "", "2"])
        precondition(MediaCommand.seek(64).arguments(for: "a") == ["command", "a", "24", "64000000"])
        precondition(MediaCommand.send(.previous).arguments(for: "a") == ["command", "a", "5"])
        precondition(MediaCommand.send(.next).arguments(for: "") == nil)
        for invalid in [-1, .nan, .infinity, 1e9, Double.greatestFiniteMagnitude] {
            precondition(MediaCommand.seek(invalid).arguments() == nil)
        }
        let state = Playback(duration: 100, elapsed: 3)
        precondition(state.seek(by: -5) == .seek(0))
        precondition(state.seek(by: 5, from: 98) == .seek(100))
        precondition(Playback().seek(by: 5) == nil)
    }

    static func checkRoutes() {
        var player = Playback(target: "123:video:", selectable: true, appID: "video", pid: 123,
                              duration: 90, elapsed: 80, commands: [12, 24])
        guard case .mediaRemote(let target) = player.route else { fatalError("Missing background route") }
        precondition(target == player.target)
        let back = player.skipButton(forward: false).command
        let forward = player.skipButton(forward: true).command
        precondition(player.resolved(back) == .send(.back15) && player.resolved(forward) == .seek(90))
        precondition(player.resolved(.seek(.nan)) == nil && player.resolved(.seek(91)) == nil)

        // Recheck a button captured before a capability or source change.
        player.prohibitsSkip = true
        precondition(player.resolved(back) == nil && player.resolved(forward) == nil)
        player.prohibitsSkip = false
        player.selectable = false
        precondition(!player.canControl && player.resolved(.send(.toggle)) == nil)
        player.appControl = AppControl(events: [.toggle: "TestTogl"], position: "time")
        guard case .appleEvents = player.route else { fatalError("Missing Apple events route") }
        precondition(player.resolved(back) == .seek(65))
        player.appID = ""
        precondition(!player.canControl)
        player.primary = true
        player.target = ""
        precondition(!player.canControl, "An invalid target must never become a system command")
    }

    static func checkBuffering() {
        for target in ["", "a"] {
            var stream = PlaybackStream()
            func sample(at time: TimeInterval, elapsed: Double? = 0, epoch: Double = 100,
                        rate: Double = 1, loading: Bool = false, duration: Double = 60) -> Playback {
                var item: [String: Any] = ["target": target, "primary": true, "title": "Video",
                    "playing": true, "duration": duration, "timestamp": epoch, "rate": rate, "isLoading": loading]
                item["elapsed"] = elapsed
                var data = try! JSONSerialization.data(withJSONObject: [item])
                data.append(10)
                return stream.read(data, at: time)[0][0]
            }
            let waiting = sample(at: 101, rate: 0)
            precondition(waiting.toggleButton.label == "Pause" && !waiting.clockAdvances)
            precondition(waiting.position(at: 114) == 0)
            precondition(waiting.endLabel(position: waiting.position(at: 114), showTotal: false) == "−1:00")
            precondition(sample(at: 115, rate: 1.5, duration: 60.01).position(at: 117) == 3,
                         "A duration correction must not count buffered time as playback")
            precondition(sample(at: 118, rate: 1.5).position(at: 119) == 6)
            precondition(sample(at: 121, rate: 0).position(at: 125) == 9)
            precondition(sample(at: 132, rate: 1.5).position(at: 134) == 12)
            let noTime = sample(at: 135, elapsed: nil)
            precondition(!noTime.clockAdvances && noTime.position(at: 140) == 0)
            let loading = sample(at: 136, elapsed: 8, loading: true)
            precondition(loading.position(at: 140) == 8 && !loading.clockAdvances)
            precondition(sample(at: 140, elapsed: 8).position(at: 144) == 12)
            let stalled = sample(at: 144, elapsed: 8, rate: 0)
            precondition(stalled.playing && stalled.position(at: 151) == 12)
            precondition(sample(at: 151, elapsed: 19, rate: 0).position(at: 155) == 19)
            precondition(sample(at: 155, elapsed: 19, rate: 0.5).position(at: 159) == 21)
            precondition(sample(at: 160, elapsed: 20).position(at: 162) == 22)
            precondition(sample(at: 165, elapsed: 20, epoch: 164).position(at: 166) == 22)
        }
        print("Buffering, first sample, seek and rate-change tests passed.")
    }
}
