import AppKit
import Observation

@MainActor @Observable
final class Player: Identifiable {
    private(set) var state = Playback()
    private(set) var source: NSRunningApplication?
    private(set) var unavailable = false
    private(set) var showTotal = false
    @ObservationIgnored fileprivate weak var group: Players?
    @ObservationIgnored private var decodedCover: NSImage?
    private var preview: (playing: Bool, timeout: Task<Void, Never>)? {
        didSet { oldValue?.timeout.cancel() }
    }

    var artworkPaused: Bool { state.hasPlayer && !(preview?.playing ?? state.playing) }

    // Minimal never requests a cover. Decode only when Cards needs one.
    var cover: NSImage? {
        guard let data = state.artwork else { return nil }
        if decodedCover == nil { decodedCover = NSImage(data: data) }
        return decodedCover
    }

    fileprivate func update(_ value: Playback, unavailable: Bool) {
        self.unavailable = unavailable
        if !value.isSameProcess(as: state) || source?.isTerminated == true {
            source = value.sourceApplication
        }
        // A legacy card can switch apps. Running cards keep independent time
        // displays and remember the last choice when their app reappears.
        if state.timeKey != value.timeKey {
            showTotal = value.timeKey.map { group?.totalTimeApps.contains($0) == true } ?? false
        }
        // MediaRemote fetches artwork separately, even mid-track during
        // seeks and playback changes. Duration can be refined in the meantime.
        let sameTrack = value.isSameTrack(as: state)
        var next = value
        if sameTrack, !value.title.isEmpty, value.artwork?.isEmpty != false {
            next.artwork = state.artwork
        }
        if state.artwork != next.artwork { decodedCover = nil }
        if let preview, !sameTrack || value.playing == preview.playing { self.preview = nil }
        state = next
    }

    func toggleTime() {
        guard state.duration > 0 else { return }
        showTotal.toggle()
        guard let timeKey = state.timeKey, let group else { return }
        if showTotal { group.totalTimeApps.insert(timeKey) } else { group.totalTimeApps.remove(timeKey) }
    }

    func togglePlayback() { send(state.toggleButton.command) }

    func send(_ command: MediaCommand?) {
        guard let group, !unavailable, let command = state.resolved(command) else { return }
        if case .seek(let position) = command {
            state.elapsed = position
            state.timestamp = Date().timeIntervalSince1970
        }
        group.send(command, for: state, onFailure: previewArtwork(for: command))
    }

    // Start the cover animation on input. Only the source drives the clock.
    private func previewArtwork(for command: MediaCommand) -> (() -> Void)? {
        let playing: Bool
        switch command {
        case .send(.toggle): playing = artworkPaused
        case .send(.play): playing = true
        case .send(.pause): playing = false
        default: return nil
        }
        // Some background players only report changes on the next one-second poll.
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            self?.preview = nil
        }
        preview = (playing, timeout)
        return { [weak self] in
            if self?.preview?.timeout == timeout { self?.preview = nil }
        }
    }
}

private extension Playback {
    // Browser helpers can report a parent app for display and activation.
    // Command routing still requires the original process identity.
    var sourceApplication: NSRunningApplication? {
        let process = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        guard let appID, process?.bundleIdentifier != appID else { return process }
        return NSRunningApplication.runningApplications(withBundleIdentifier: appID).first ?? process
    }
}

@MainActor @Observable
final class Players {
    private let remote: any PlaybackRemote
    private var cancelStream: (() -> Void)?
    private var generation = 0
    private var refresh: Task<Void, Never>?
    fileprivate var totalTimeApps = Set<String>()
    private(set) var cards: [Player] = []
    var onChange: (() -> Void)?
    var onCommandFailure: ((PlaybackFailure) -> Void)?
    var isConnected: Bool { cancelStream != nil || refresh != nil }

    // Never substitute a background player for the system client.
    var active: Player? { cards.first { !$0.state.background } }

    init(remote: any PlaybackRemote = MediaRemote()) {
        self.remote = remote
        update([])
    }

    func update(_ states: [Playback], unavailable: Bool = false) {
        let items = states.isEmpty ? [Playback()] : states
        var remaining = Dictionary(items.lazy.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        // Keep survivors in their original order, then append new targets in stream order.
        var next = cards.filter { card in
            guard let value = remaining.removeValue(forKey: card.state.target) else {
                card.group = nil
                return false
            }
            card.update(value, unavailable: unavailable)
            return true
        }
        for item in items {
            guard let value = remaining.removeValue(forKey: item.target) else { continue }
            let card = Player()
            card.group = self
            card.update(value, unavailable: unavailable)
            next.append(card)
        }
        if !next.elementsEqual(cards, by: ===) { cards = next }
        onChange?()
    }

    func connect() {
        disconnect()
        let id = generation
        do {
            cancelStream = try remote.stream { [weak self] value in
                guard let self, generation == id else { return }
                guard let value else { disconnected(); return }
                update(value)
            }
        } catch {
            disconnected()
        }
    }

    // Closing the UI stops all reads. Keep the last in-memory snapshot until
    // the next stream replaces it, including an explicit empty session list.
    func disconnect() {
        generation += 1
        refresh?.cancel()
        refresh = nil
        cancelStream?()
        cancelStream = nil
    }

    private func disconnected() {
        disconnect()
        reconnect(after: .seconds(3))
        update([], unavailable: true)
    }

    private func reconnect(after delay: Duration) {
        refresh?.cancel()
        refresh = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.connect()
        }
    }

    func handleShortcut(_ event: NSEvent, menu: NSMenu? = nil, dismiss: (() -> Void)? = nil) -> Bool {
        guard event.modifierFlags.intersection([.control, .option, .command]).isEmpty else { return false }
        switch event.keyCode {
        case 53: // Escape is native in NSMenu.
            guard let dismiss else { return false }
            dismiss()
        case 49: // Space
            if !event.isARepeat { active?.togglePlayback() }
        case 123, 124: // Left, right
            // Let AppKit navigate into and out of the Player Style submenu.
            guard menu?.highlightedItem?.submenu == nil, let player = active,
                  let seek = player.state.seek(by: event.keyCode == 124 ? 5 : -5) else { return false }
            player.send(seek)
        default: return false
        }
        return true
    }

    // Only menu bar and Minimal controls follow the system player.
    func sendToSystem(_ command: MediaCommand, onFailure: (() -> Void)? = nil) {
        send(command, for: Playback(), onFailure: onFailure)
    }

    fileprivate func send(_ command: MediaCommand, for state: Playback, onFailure: (() -> Void)?) {
        let id = generation
        remote.send(command, for: state) { [weak self] failure in
            guard let self, generation == id else { return }
            guard let failure else {
                // Allow time for a first-use permission dialog before refreshing
                // players that don't broadcast a new timestamp after seeking.
                if case .seek = command, cancelStream != nil { reconnect(after: .milliseconds(850)) }
                return
            }
            onFailure?()
            onCommandFailure?(failure)
            if cancelStream != nil { connect() }
        }
    }
}
