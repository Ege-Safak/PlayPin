import AppKit
import Observation
import SwiftUI

// Brief gaps in a queue and its artwork settle independently. These deadlines
// only affect what is displayed and never initiate a MediaRemote read.
private let transitionWindow: Duration = .milliseconds(75)

@MainActor
private func after(_ delay: Duration, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task {
        do { try await Task.sleep(for: delay) } catch { return }
        action()
    }
}

@MainActor @Observable
final class Player: Identifiable {
    private(set) var state = Playback()
    private(set) var source: NSRunningApplication?
    private(set) var unavailable = false
    private(set) var showTotal = false
    private(set) var trackRevision = 0
    @ObservationIgnored fileprivate weak var group: Players?
    @ObservationIgnored private var decodedCover: NSImage?
    private var transition: (track: Playback, timeout: Task<Void, Never>)? {
        didSet { oldValue?.timeout.cancel() }
    }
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
    var details: Playback { transition?.track ?? state }

    // Minimal never requests a cover. Decode only when Cards needs one.
    var cover: NSImage? {
        guard let data = details.artwork else { return nil }
        if decodedCover == nil { decodedCover = NSImage(data: data) }
        return decodedCover
    }

    fileprivate func update(_ value: Playback, unavailable: Bool, visible: Bool = false) {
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
        let sameTrack = value.isSameTrack(as: state)
        if !sameTrack { trackRevision += 1 }
        if let preview, !sameTrack || value.playing == preview.playing { self.preview = nil }

        // A partial update can refer to a different track than the one still
        // on screen. Only the displayed track has a cover we can reuse.
        let previous = details
        let sameDetails = transition == nil ? sameTrack : value.isSameTrack(as: previous)
        var next = value
        if next.artwork?.isEmpty == true { next.artwork = nil }
        if sameDetails, !next.title.isEmpty, next.artwork == nil {
            next.artwork = previous.artwork
        }
        state = next

        // Hold title and cover together, without delaying controls or restarting
        // the deadline on each incomplete update.
        let losingCover = previous.artwork != nil && next.artwork == nil
        if visible, sameProcess, !sameDetails, !previous.title.isEmpty, next.title.isEmpty || losingCover {
            guard transition == nil else { return }
            transition = (previous, after(transitionWindow) { [weak self] in
                self?.decodedCover = nil
                self?.transition = nil
            })
        } else {
            transition = nil
            if previous.artwork != next.artwork { decodedCover = nil }
        }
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

    fileprivate func clearPreview() {
        preview = nil
        if transition != nil {
            transition = nil
            decodedCover = nil
        }
    }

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
        // Roll back an unconfirmed press without querying the player again.
        let timeout = after(.milliseconds(1200)) { [weak self] in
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
    private static let restartDelays: [Duration] = [.milliseconds(50), .milliseconds(250)]
    static let failureTitle = "Playback helper failed"
    static let retryHint = "Reopen the menu to retry."
    static var attemptLimit: Int { restartDelays.count + 1 }
    private enum Snapshot { case none, ready, unavailable }
    private let remote: any PlaybackRemote
    @ObservationIgnored private var cancelStream: (() -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var removal: Task<Void, Never>? {
        didSet { oldValue?.cancel() }
    }
    @ObservationIgnored private var snapshot = Snapshot.none
    @ObservationIgnored var cardsVisible = false
    let settings: Settings
    private(set) var cards: [Player] = []
    var onChange: (() -> Void)?
    var onCommandFailure: ((PlaybackFailure) -> Void)?
    // A failed stream still owns a dismissible menu until the user closes it.
    var isConnected: Bool { cancelStream != nil || snapshot == .unavailable }
    var awaitingSnapshot: Bool { cancelStream != nil && snapshot == .none }

    // Never substitute a background player for the system client.
    var active: Player? { cards.first { $0.group != nil && !$0.state.background } }

    init(remote: any PlaybackRemote = MediaRemote(), settings: Settings = Settings()) {
        self.remote = remote
        self.settings = settings
        update([])
    }

    func update(_ states: [Playback], unavailable: Bool = false) {
        let visible = cardsVisible && snapshot == .ready && !unavailable
        let openingGap = states.isEmpty && awaitingSnapshot && settings.style == .cards
        let allowGap = openingGap || (visible && states.count < cards.count && cards.contains { $0.state.hasPlayer })
        let items = states.isEmpty && !allowGap ? [Playback()] : states
        var remaining = Dictionary(items.lazy.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        // Keep survivors in their original order, then append new targets in stream order.
        var next = cards.filter { card in
            guard let value = remaining.removeValue(forKey: card.state.target) else {
                card.group = nil
                return false
            }
            card.group = self
            card.update(value, unavailable: unavailable, visible: visible)
            return true
        }
        // Only removals are delayed. A new target replaces the old one immediately.
        // An empty first reply must not discard the cover before the queue settles.
        if allowGap && remaining.isEmpty && next.count < cards.count {
            guard removal == nil else { return }
            removal = after(openingGap ? .milliseconds(60) : transitionWindow) { [weak self] in
                guard let self else { return }
                removal = nil
                cards.removeAll { $0.group == nil }
                if cards.isEmpty { update([Playback()]) } else { onChange?() }
            }
            return
        }
        removal = nil
        snapshot = unavailable ? .unavailable : .ready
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
        restarts = 0
        startStream()
    }

    private func startStream() {
        let id = generation
        do {
            cancelStream = try remote.stream { [weak self] value in
                guard let self, generation == id else { return }
                guard let value else { streamFailed(); return }
                withTransaction(\.disablesAnimations, awaitingSnapshot) { update(value) }
            }
        } catch {
            streamFailed()
        }
    }

    // Closing the UI stops all reads. Keep the last in-memory snapshot until
    // the next stream replaces it, including an explicit empty session list.
    func disconnect() {
        generation += 1
        snapshot = .none
        for card in cards { card.clearPreview() }
        removal = nil
        cancelStream?()
        cancelStream = nil
    }

    private func streamFailed() {
        disconnect()
        // Limit restarts even if a broken helper sends one snapshot before each exit.
        guard restarts < Self.restartDelays.count else {
            update([], unavailable: true)
            return
        }
        let delay = Self.restartDelays[restarts]
        restarts += 1
        let retry = after(delay) { [weak self] in self?.startStream() }
        cancelStream = { retry.cancel() }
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

    // Menu bar and Minimal buttons follow the system player. Only a current
    // snapshot can tell us which way to toggle.
    func send(_ requested: MediaCommand?, to card: Player? = nil, onFailure: (() -> Void)? = nil) {
        guard !awaitingSnapshot || restarts == 0 else { return }
        let destination = card?.state ?? Playback()
        let player = snapshot == .ready ? (card ?? active) : nil
        guard var command = (player?.state ?? destination).resolved(requested) else { return }
        if command == .send(.toggle), let player {
            command = .send(player.controls.toggleAction)
        }
        let rollback = player?.previewPlayback(for: command)
        let id = generation
        remote.send(command, for: destination) { [weak self] failure in
            guard let self, generation == id else { return }
            guard let failure else { return }
            rollback?()
            onFailure?()
            onCommandFailure?(failure)
            if cancelStream != nil {
                disconnect()
                startStream()
            }
        }
    }
}
