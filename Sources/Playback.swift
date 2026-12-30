import Foundation

enum PlaybackFailure: Error {
    case unavailable, automationDenied
}

// MediaRemote wire IDs. The same actions key the Apple event dictionary.
enum Transport: Int, Sendable {
    case play = 0, pause = 1, toggle = 2, next = 4, previous = 5, back15 = 12, forward15 = 13
}

enum MediaCommand: Equatable, Sendable {
    case send(Transport)
    case seek(TimeInterval)

    static let seekID = 24
}

struct Playback: Sendable {
    var target: String?
    var primary = false
    var selectable = false
    var title = ""
    var artist = ""
    var appID: String?
    var pid: Int32?
    var artwork: Data?
    var artworkPending = false
    var playing = false
    var isLoading = false
    var duration: TimeInterval = 0
    var elapsed: TimeInterval = 0
    var timestamp: TimeInterval = 0
    var rate: Double = 1
    var commands: Set<Int>?
    var prohibitsSkip = false
    var appControl: AppControl?

    var hasPlayer: Bool { pid != nil || appID != nil || !title.isEmpty }
    var background: Bool { target != nil && !primary }
    var needsAppControl: Bool { background && !selectable }

    // A nil MediaRemote target means the system player. A missing route
    // means the card cannot be controlled, even if another player is active.
    enum Route {
        case mediaRemote(String?)
        case appleEvents(AppControl)
    }

    var route: Route? {
        guard target?.isEmpty != true else { return nil }
        if background {
            guard let appID, !appID.isEmpty, let pid, pid > 0 else { return nil }
            if needsAppControl { return appControl.map(Route.appleEvents) }
        }
        return .mediaRemote(target)
    }

    var canControl: Bool { route != nil }

    var canSeek: Bool {
        guard let route, duration > 0, commands?.contains(MediaCommand.seekID) != false else { return false }
        if case .appleEvents(let control) = route { return control.position != nil }
        return true
    }

    func seek(by offset: TimeInterval, from start: TimeInterval? = nil) -> MediaCommand? {
        guard canSeek else { return nil }
        let current = start ?? position(at: Date().timeIntervalSince1970)
        return .seek(min(duration, max(0, current + offset)))
    }

    func isSameProcess(as other: Playback) -> Bool {
        pid == other.pid && appID == other.appID
    }

    func isSameTrack(as other: Playback) -> Bool {
        // Allow missing durations and small corrections as metadata settles.
        target == other.target && isSameProcess(as: other) && title == other.title && artist == other.artist &&
            (duration <= 0 || other.duration <= 0 || abs(duration - other.duration) <= 1)
    }

    // Both presentations use the same labels, glyphs and supported actions.
    // Only the destination differs (system controls vs. an individual card).
    typealias Control = (symbol: String, label: String, command: MediaCommand?)

    var toggleButton: Control {
        let command: MediaCommand? = canControl ? .send(.toggle) : nil
        return playing ? ("pause.fill", "Pause", command) : ("play.fill", "Play", command)
    }

    // Two system toggles can both act on the same stale playback state.
    // Resolve the intended direction at press time, even before the next snapshot.
    var toggleAction: Transport {
        let action: Transport = playing ? .pause : .play
        if case .appleEvents(let control) = route {
            return control.events[action] == nil ? .toggle : action
        }
        return commands?.contains(action.rawValue) == true ? action : .toggle
    }

    func skipButton(forward: Bool) -> Control {
        let track = resolved(.send(forward ? .next : .previous))
        let jump = MediaCommand.send(forward ? .forward15 : .back15)
        if track == nil, resolved(jump) != nil {
            return (forward ? "goforward.15" : "gobackward.15",
                    forward ? "Forward 15 seconds" : "Back 15 seconds", jump)
        }
        return (forward ? "forward.fill" : "backward.fill", forward ? "Next Track" : "Previous Track", track)
    }

    // Use the same checks when rendering and pressing a button. Resolve jumps
    // again on press so repeated clicks build on the most recent seek.
    func resolved(_ command: MediaCommand?) -> MediaCommand? {
        guard let route, let command else { return nil }
        switch command {
        case .seek(let position):
            return canSeek && (0...duration).contains(position) ? command : nil
        case .send(.play), .send(.pause), .send(.toggle):
            return command
        case .send(let action):
            guard hasPlayer, !prohibitsSkip else { return nil }
            if action == .forward15 || action == .back15 {
                if case .mediaRemote = route, commands?.contains(action.rawValue) == true { return command }
                return seek(by: action == .forward15 ? 15 : -15)
            }
            if case .appleEvents(let control) = route, control.events[action] == nil { return nil }
            return commands?.contains(action.rawValue) == false ? nil : command
        }
    }

    // A player can still accept Pause while it waits for video data.
    // Only advance from an actual position sample at a nonzero rate.
    var clockAdvances: Bool { playing && !isLoading && rate != 0 && timestamp > 0 }

    func position(at now: TimeInterval) -> TimeInterval {
        let delta = clockAdvances ? max(0, now - timestamp) * rate : 0
        let position = max(0, elapsed + delta)
        return duration > 0 ? min(duration, position) : position
    }

    func endLabel(position: TimeInterval, showTotal: Bool) -> String {
        guard duration > 0 else { return "–:––" }
        return showTotal ? Self.clock(duration) : "−" + Self.clock(duration - position)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(min(max(0, seconds), 999_999_999))
        let minutes = total / 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, total % 60)
        }
        return String(format: "%d:%02d", minutes, total % 60)
    }
}
