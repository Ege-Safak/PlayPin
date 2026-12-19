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

    static func checkTimeMode() {
        let players = Players(remote: TestRemote())
        let first = Playback(appID: "one", duration: 30)
        players.update([first])
        players.active?.toggleTime()
        precondition(players.active?.showTotal == true)
        players.update([Playback(appID: "two", duration: 30)])
        precondition(players.active?.showTotal == false)
        players.update([first])
        precondition(players.active?.showTotal == true)

        let a = Playback(target: "a", appID: "one", duration: 30)
        let b = Playback(target: "b", appID: "one", duration: 30)
        players.update([a, b])
        players.cards[1].toggleTime()
        players.update([b, a])
        precondition(players.cards.map(\.showTotal) == [true, false])
    }
}
