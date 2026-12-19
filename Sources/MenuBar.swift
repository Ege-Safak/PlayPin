import AppKit

// NSMenu consumes events in its tracking loop, before sendEvent or local monitors.
final class PlayPinApplication: NSApplication {
    override func nextEvent(matching mask: NSEvent.EventTypeMask, until date: Date?,
                            inMode mode: RunLoop.Mode, dequeue: Bool) -> NSEvent? {
        while let event = super.nextEvent(matching: mask, until: date, inMode: mode, dequeue: dequeue) {
            guard dequeue, mode == .eventTracking,
                  let bar = delegate as? MenuBar, bar.handleMenuEvent(event) else { return event }
        }
        return nil
    }
}

@MainActor
final class MenuBar: NSObject, NSApplicationDelegate {
    private static let metadataWait = 0.15
    private static let artworkWait = 0.4

    let status = PlaybackStatusItem()
    let players: Players
    private let settings: Settings
    private var dismissedAt: TimeInterval = 0
    private var opening: Timer?
    private var outsideMonitor: Any?
    private var panel: CardsPanel?
    private(set) var openMenu: NSMenu?
    private var minimalControls: MinimalControls? { openMenu?.items.first?.view as? MinimalControls }

    init(settings: Settings = Settings(), players: Players = Players()) {
        self.settings = settings
        self.players = players
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.install(menuFirst: settings.menuFirst) { [weak self] in self?.handleStatusPress($0) }
        guard status.button != nil else { return }
        players.onChange = { [weak self] in self?.playbackChanged() }
        players.onCommandFailure = Self.showCommandFailure

        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dismiss), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        status.stopMonitoring()
        players.onChange = nil
        dismiss()
        players.update([])
    }

    private static func showCommandFailure(_ failure: PlaybackFailure) {
        guard failure == .automationDenied else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Automation access is off"
        alert.informativeText = "Allow PlayPin to control this player in System Settings → Privacy & Security → Automation."
        alert.runModal()
    }

    // The macOS 27 delegate supplies no event for a primary click.
    private func handleStatusPress(_ event: NSEvent?) {
        let middle = event?.type == .otherMouseDown
        let right = event?.type == .rightMouseDown
        if !middle, settings.opensControls(rightClick: right, modifiers: event?.modifierFlags ?? []) {
            // A press forwarded by NSMenu after dismissal must not reopen the controls.
            if let event, event.isButtonDown, event.timestamp <= dismissedAt { return }
            if players.isConnected { dismiss() } else { openControls() }
            return
        }
        players.sendToSystem(.send(.toggle))
        // Button actions can clear AppKit's highlight while Cards stays open.
        guard !middle else { return }
        DispatchQueue.main.async { [weak self] in
            if self?.panel?.isVisible == true { self?.status.button?.highlight(true) }
        }
    }

    fileprivate func handleMenuEvent(_ event: NSEvent) -> Bool {
        guard let openMenu else { return false }
        if event.type == .keyDown {
            return minimalControls?.window?.isVisible == true && players.handleShortcut(event, menu: openMenu)
        }
        return status.handleMenuEvent(event)
    }

    private func openControls() {
        scheduleControls(after: settings.style == .cards ? Self.artworkWait : Self.metadataWait)
        players.connect()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            self?.outsideClick(at: event.screenPoint)
        }
    }

    // Both first open and style changes must be cancellable during the delay.
    private func scheduleControls(after delay: TimeInterval) {
        opening = Timer.scheduledTimer(timeInterval: delay, target: self, selector: #selector(showControls),
                                       userInfo: nil, repeats: false)
    }

    private func playbackChanged() {
        guard let opening else {
            if let minimalControls { minimalControls.update() } else { panel?.layoutCards() }
            return
        }
        // Open NSMenu outside the stream callback. Pending artwork gets the
        // original deadline, other missing covers get a short grace period.
        var delay: TimeInterval = 0
        if settings.style == .cards {
            for card in players.cards where card.cover == nil {
                if card.state.artworkPending { return }
                delay = Self.metadataWait
            }
        }
        opening.fireDate = min(opening.fireDate, Date().addingTimeInterval(delay))
    }

    @objc private func showControls() {
        opening = nil
        guard players.isConnected, let button = status.button else { dismiss(); return }
        status.highlight(true)
        if settings.style == .minimal { showMenu(in: button); return }

        guard let window = button.window, let screen = window.screen else { dismiss(); return }
        if panel == nil {
            panel = CardsPanel(players: players, dismiss: { [weak self] in self?.dismiss() },
                               showSettings: { [weak self] in self?.showMenu(in: $0) })
        }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        panel?.show(below: rect, on: screen)
    }

    private func showMenu(in view: NSView) {
        let style = settings.style
        let menu = settings.makeMenu()
        openMenu = menu
        if style == .minimal {
            MinimalControls(players: players).show(menu, below: view)
        } else {
            let gear = PlayerCard.settingsFrame
            let point = NSPoint(x: gear.maxX - menu.size.width, y: gear.maxY + 2)
            menu.popUp(positioning: nil, at: point, in: view)
        }
        openMenu = nil

        // Read the final preferences once AppKit has finished tracking the submenu.
        status.updateLabel(menuFirst: settings.menuFirst)
        guard players.isConnected else { return }
        if style != settings.style {
            panel?.hide()
            scheduleControls(after: 0)
        } else if style == .minimal {
            dismiss()
        }
    }

    func outsideClick(at point: NSPoint) {
        // Let the status button handle its own presses.
        if minimalControls == nil, !status.contains(point) { dismiss() }
    }

    @objc private func dismiss() {
        dismissedAt = ProcessInfo.processInfo.systemUptime
        opening?.invalidate()
        opening = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        openMenu?.cancelTrackingWithoutAnimation()
        panel?.hide()
        status.highlight(false)
        players.disconnect()
    }
}
