import Foundation

// All test gestures, including status shortcuts, stay inside the simulator.
@MainActor
final class TestRemote: PlaybackRemote {
    var commands: [MediaCommand] = []
    var targets: [String?] = []
    var sessions: [Playback] = []
    var receive: ReceivePlayers?
    var streamStarts = 0
    var streamStops = 0
    var autoPublish = true
    var failure: PlaybackFailure?

    func stream(receive: @escaping ReceivePlayers) throws -> () -> Void {
        streamStarts += 1
        self.receive = receive
        let snapshot = sessions
        if autoPublish { DispatchQueue.main.async { receive(snapshot) } }
        return { self.streamStops += 1 }
    }

    func send(_ command: MediaCommand, for state: Playback, completion: @escaping CommandCompletion) {
        commands.append(command)
        targets.append(state.target)
        completion(failure)
    }
}

@MainActor
enum PlayerTests {
    static func run() {
        checkTimeMode()
        checkArtworkFeedback()
        checkArtworkReuse()
        checkRapidPlayback()
        checkSystemCommands()
        let remote = TestRemote()
        remote.autoPublish = false
        let players = Players(remote: remote)
        players.connect()
        let session = Playback(target: "101:app:", title: "Podcast", appID: "app", pid: 101,
                               duration: 90, elapsed: 35, commands: [12, 13, 24],
                               appControl: AppControl(events: [.toggle: "testTogl"], position: "time"))
        remote.receive?([session, session])
        precondition(players.active == nil && players.cards.count == 1)
        let card = players.cards[0]
        card.send(card.state.skipButton(forward: true).command)
        card.send(card.state.skipButton(forward: true).command)
        card.send(card.state.skipButton(forward: false).command)
        precondition(remote.commands == [.seek(50), .seek(65), .seek(50)])
        precondition(remote.targets.allSatisfy { $0 == session.target })

        var denied = false
        players.onCommandFailure = { denied = $0 == .automationDenied }
        remote.failure = .automationDenied
        card.send(.send(.toggle))
        precondition(card.artworkPaused, "A rejected command must restore the cover immediately")
        precondition(denied && remote.streamStarts == 2 && remote.streamStops == 1)
        let obsolete = remote.receive!
        var reportedFailure = false
        players.onChange = { reportedFailure = players.active?.unavailable == true && players.isConnected }
        obsolete(nil)
        players.onChange = nil
        precondition(reportedFailure, "The UI must see the failed stream and pending reconnect together")
        obsolete([session])
        precondition(players.active?.unavailable == true)
        card.send(.send(.toggle))
        precondition(remote.commands.count == 4, "Removed cards must not dispatch")
        players.connect()
        remote.receive?([])
        precondition(players.active?.unavailable == false && players.active?.state.hasPlayer == false)
        players.disconnect()
        precondition(!players.isConnected && remote.streamStops == remote.streamStarts)
        print("Player identity, relative seeks, error recovery and teardown passed.")
    }

    static func checkArtworkFeedback() {
        let players = Players(remote: TestRemote())
        var track = Playback(title: "One", playing: true)
        players.update([track])
        let card = players.active!
        card.send(.send(.pause))
        players.update([track])
        precondition(card.artworkPaused && card.state.playing)
        track.playing = false
        players.update([track])
        track.playing = true
        players.update([track])
        precondition(!card.artworkPaused, "Follow external changes after confirmation")
        card.send(.send(.toggle))
        precondition(card.artworkPaused)
        card.send(.send(.toggle))
        precondition(!card.artworkPaused)
        track.title = "Two"
        track.playing = false
        players.update([track])
        precondition(card.artworkPaused, "Do not carry a preview to another track")
        card.send(.send(.play))
        precondition(!card.artworkPaused && !card.state.playing)
    }

    static func checkArtworkReuse() {
        let players = Players(remote: TestRemote())
        let cover = Data("cover".utf8)
        for (before, after, reuse) in [(90.0, 90.01, true), (90, 91, true), (90, 91.01, false),
                                       (90, 60, false), (90, 0, true), (0, 90, true)] {
            var track = Playback(title: "Same title", artist: "Same artist", artwork: cover, duration: before)
            players.update([track])
            track.artwork = nil
            track.duration = after
            players.update([track])
            precondition(players.active?.state.artwork == (reuse ? cover : nil),
                         "Unexpected artwork reuse for durations \(before) → \(after)")
        }
    }

    static func checkRapidPlayback() {
        let remote = TestRemote()
        let players = Players(remote: remote)
        var track = Playback(target: "101:music:", primary: true, title: "One", playing: true, commands: [0, 1, 2])
        players.update([track])
        let card = players.active!
        let button = card.controls.toggleButton
        card.send(button.command)
        precondition(card.controls.toggleButton.label == "Play" && card.state.playing)
        players.update([track]) // A stale snapshot arrives before the second press.
        card.send(button.command) // SwiftUI may still have the original button.
        precondition(remote.commands == [.send(.pause), .send(.play)])
        precondition(remote.targets == [track.target, track.target])
        track.playing = false
        players.update([track])
        precondition(card.controls.toggleButton.label == "Pause" && !card.artworkPaused)
        track.playing = true
        players.update([track])
        track.playing = false
        players.update([track])
        card.togglePlayback()
        card.togglePlayback()
        precondition(remote.commands.suffix(2) == [.send(.play), .send(.pause)])
        precondition(card.controls.toggleButton.label == "Play" && card.artworkPaused)
    }

    static func checkSystemCommands() {
        let remote = TestRemote()
        remote.autoPublish = false
        let players = Players(remote: remote)
        let track = Playback(target: "1:app:", primary: true, title: "Video", playing: true,
                             duration: 90, elapsed: 30, rate: 0, commands: [0, 1, 2, 24])
        players.connect()
        remote.receive?([track])
        let card = players.active!
        players.disconnect()
        players.send(.send(.toggle))
        players.connect()
        players.send(.send(.toggle))
        card.togglePlayback()
        precondition(remote.commands == Array(repeating: .send(.toggle), count: 3),
                     "Cached cards must not decide whether to play or pause")
        precondition(remote.targets == [nil, nil, track.target])
        remote.receive?([track])
        players.send(.send(.toggle))
        precondition(remote.commands.last == .send(.pause))

        // Minimal uses the system route even when a jump falls back to seeking.
        for _ in 0..<2 { players.send(.send(.forward15)) }
        precondition(remote.commands.suffix(2) == [.seek(45), .seek(60)])
        precondition(remote.targets.suffix(3).allSatisfy { $0 == nil })
        players.disconnect()
        precondition(!card.artworkPaused, "A pending command must not override the next session")
    }

    static func checkTimeMode() {
        let suite = "PlayPin.TimeTests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        func launch() -> Players {
            Players(remote: TestRemote(), settings: Settings(defaults: UserDefaults(suiteName: suite)!))
        }
        let players = launch()
        let first = Playback(appID: "one", duration: 30)
        players.update([first])
        precondition(players.active?.showTotal == false)
        players.active?.toggleTime()
        precondition(players.active?.showTotal == true)
        players.update([Playback(appID: "two", duration: 30)])
        precondition(players.active?.showTotal == false)
        players.update([first])
        precondition(players.active?.showTotal == true)

        let a = Playback(target: "a", appID: "one", duration: 30)
        let b = Playback(target: "b", appID: "one", duration: 30)
        let reopened = launch()
        reopened.update([a, b])
        precondition(reopened.cards.map(\.showTotal) == [true, true])
        reopened.cards[1].toggleTime()
        reopened.update([b, a])
        precondition(reopened.cards.map(\.showTotal) == [true, false])

        let unknown = Playback(target: "10::", duration: 30)
        reopened.update([unknown])
        reopened.cards[0].toggleTime()
        reopened.update([])
        reopened.update([unknown])
        precondition(reopened.cards[0].showTotal)
        let restored = launch()
        restored.update([first, unknown])
        precondition(restored.cards.map(\.showTotal) == [false, false])
        print("Per-app time preferences and session-only targets passed.")
    }
}
