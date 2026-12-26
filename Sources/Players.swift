import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class Player: Identifiable {
    private(set) var state = Playback()
    private(set) var source: NSRunningApplication?
    private(set) var unavailable = false
    private(set) var showTotal = false
    private(set) var trackRevision = 0
    @ObservationIgnored fileprivate weak var group: Players?
    @ObservationIgnored private var decodedCover: NSImage?
    private var preview: (playing: Bool, timeout: Task<Void, Never>)? {
        didSet { oldValue?.timeout.cancel() }
    }

    // Only the source drives the clock. Controls follow the last press immediately.
    var controls: Playback {
        var current = state
        current.playing = preview?.playing ?? state.playing
        return current
    }

    var artworkPaused: Bool { state.hasPlayer && !controls.playing }

    // Minimal never requests a cover. Decode only when Cards needs one.
    var cover: NSImage? {
        guard let data = state.artwork else { return nil }
        if decodedCover == nil { decodedCover = NSImage(data: data) }
        return decodedCover
    }

    fileprivate func update(_ value: Playback, unavailable: Bool) {
        self.unavailable = unavailable
        let sameProcess = value.isSameProcess(as: state)
        if !sameProcess || source?.isTerminated == true {
            source = value.sourceApplication
        }
        // A legacy card can switch apps. Running cards keep independent time
        // displays and remember the last choice when their app reappears.
        if !sameProcess || state.target != value.target {
            showTotal = group?.settings.showsTotal(for: value) ?? false
        }
        // MediaRemote fetches artwork separately, even mid-track during
        // seeks and playback changes. Duration can be refined in the meantime.
        let sameTrack = value.isSameTrack(as: state)
        if !sameTrack { trackRevision += 1 }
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
        group?.settings.rememberTimeMode(showTotal, for: state)
    }

    func togglePlayback() { send(.send(.toggle)) }

    func send(_ command: MediaCommand?) {
        guard !unavailable else { return }
        group?.send(command, to: self)
    }

    fileprivate func clearPreview() { preview = nil }

    fileprivate func previewPlayback(for command: MediaCommand) -> (() -> Void)? {
        let playing: Bool
        switch command {
        case .seek(let position):
            state.elapsed = position
            state.timestamp = Date().timeIntervalSince1970
            return nil
        case .send(.toggle): playing = !controls.playing
        case .send(.play): playing = true
        case .send(.pause): playing = false
        default: return nil
        }
        guard state.hasPlayer else { return nil }
        // Some background players only report changes on the next one-second poll.
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            self?.preview = nil
            self?.group?.onChange?()
        }
        preview = (playing, timeout)
        group?.onChange?()
        return { [weak self] in
            guard let self, preview?.timeout == timeout else { return }
            preview = nil
            group?.onChange?()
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
    private var hasSnapshot = false
    let settings: Settings
    private(set) var cards: [Player] = []
    var onChange: (() -> Void)?
    var onCommandFailure: ((PlaybackFailure) -> Void)?
    var isConnected: Bool { cancelStream != nil || refresh != nil }

    // Never substitute a background player for the system client.
    var active: Player? { cards.first { !$0.state.background } }

    init(remote: any PlaybackRemote = MediaRemote(), settings: Settings = Settings()) {
        self.remote = remote
        self.settings = settings
        update([])
    }

    func update(_ states: [Playback], unavailable: Bool = false) {
        hasSnapshot = !unavailable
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
                // Reopening can show cached cards before the stream catches up.
                withTransaction(\.disablesAnimations, !hasSnapshot) { update(value) }
            }
        } catch {
            disconnected()
        }
    }

    // Closing the UI stops all reads. Keep the last in-memory snapshot until
    // the next stream replaces it, including an explicit empty session list.
    func disconnect() {
        generation += 1
        hasSnapshot = false
        for card in cards { card.clearPreview() }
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

    // Menu bar and Minimal buttons follow the system player. Cached cards can
    // be visible before the first snapshot, but can't tell us which way to toggle.
    func send(_ requested: MediaCommand?, to card: Player? = nil, onFailure: (() -> Void)? = nil) {
        let destination = card?.state ?? Playback()
        let player = hasSnapshot ? (card ?? active) : nil
        guard var command = (player?.state ?? destination).resolved(requested) else { return }
        if command == .send(.toggle), let player {
            command = .send(player.controls.toggleAction)
        }
        let rollback = player?.previewPlayback(for: command)
        let id = generation
        remote.send(command, for: destination) { [weak self] failure in
            guard let self, generation == id else { return }
            guard let failure else {
                // Allow time for a first-use permission dialog before refreshing
                // players that don't broadcast a new timestamp after seeking.
                if case .seek = command, cancelStream != nil { reconnect(after: .milliseconds(850)) }
                return
            }
            rollback?()
            onFailure?()
            onCommandFailure?(failure)
            if cancelStream != nil { connect() }
        }
    }
}
