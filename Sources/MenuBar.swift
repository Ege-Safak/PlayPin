import AppKit

extension NSWindow {
    // The status button can be shorter than the menu bar.
    func menuBarAnchor(on screen: NSScreen) -> NSPoint {
        NSPoint(x: frame.midX, y: min(frame.minY, screen.visibleFrame.maxY))
    }

    func configureMenuWindow() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
    }

    static func menuOverlay() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.configureMenuWindow()
        window.ignoresMouseEvents = true
        return window
    }
}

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
final class MenuBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let status = PlaybackStatusItem()
    let players: Players
    private var settings: Settings { players.settings }
    private var dismissedAt: TimeInterval = 0
    private var opening: Timer?
    private var outsideMonitor: Any?
    private var panel: CardsPanel?
    private(set) var openMenu: NSMenu?
    private var minimalControls: MinimalControls? { openMenu?.items.first?.view as? MinimalControls }
    private var controlsVisible: Bool {
        panel?.isVisible == true || minimalControls?.window?.isVisible == true
    }

    init(settings: Settings = Settings(), remote: any PlaybackRemote = MediaRemote()) {
        self.players = Players(remote: remote, settings: settings)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.install(menuFirst: settings.menuFirst,
                       onPress: { [weak self] in self?.handleStatusPress($0) },
                       onDismiss: { [weak self] in self?.dismiss() })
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
        // A native press can arrive after the click setting changed or the menu closed.
        if status.isHighlighted && !controlsVisible { dismiss() }
        players.send(.send(.toggle))
    }

    fileprivate func handleMenuEvent(_ event: NSEvent) -> Bool {
        guard let openMenu else { return false }
        if event.type == .keyDown {
            return minimalControls?.window?.isVisible == true && players.handleShortcut(event, menu: openMenu)
        }
        return status.handleMenuEvent(event)
    }

    private func openControls() {
        players.connect()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in self?.outsideClick(event)
        }
    }

    private func scheduleControls() {
        // Background artwork must never hold up a ready player.
        let track = players.active?.state
        let waitForCover = settings.style == .cards && track?.artworkPending == true && track?.artwork == nil

        // A complete update can open sooner. Further updates never extend the wait.
        if let opening {
            if !waitForCover { opening.fireDate = .now }
            return
        }
        // Enter NSMenu tracking outside the stream callback.
        opening = Timer.scheduledTimer(timeInterval: waitForCover ? 0.025 : 0, target: self,
                                       selector: #selector(showControls), userInfo: nil, repeats: false)
    }

    private func playbackChanged() {
        if let minimalControls { minimalControls.update() }
        else if panel?.isVisible == true { panel?.layoutCards() }
        else if players.isConnected { scheduleControls() }
    }

    @objc private func showControls() {
        opening = nil
        guard players.isConnected, let button = status.button else { dismiss(); return }
        guard !players.awaitingSnapshot else { return }
        if settings.style == .minimal { showMenu(in: button); return }

        guard let window = button.window, let screen = window.screen else { dismiss(); return }
        if panel == nil {
            panel = CardsPanel(players: players, dismiss: { [weak self] in self?.dismiss() },
                               showSettings: { [weak self] in self?.showMenu(in: $0) })
        }
        panel?.show(below: window.menuBarAnchor(on: screen), on: screen)
        status.update(menuFirst: settings.menuFirst, controlsVisible: controlsVisible)
    }

    func menuWillOpen(_ menu: NSMenu) {
        status.update(menuFirst: settings.menuFirst, controlsVisible: true)
    }

    private func showMenu(in view: NSView) {
        let style = settings.style
        let menu = settings.makeMenu()
        openMenu = menu
        if style == .minimal {
            menu.delegate = self
            MinimalControls(players: players).show(menu, below: view)
        } else {
            let gear = PlayerCard.settingsFrame
            let point = NSPoint(x: gear.maxX - menu.size.width, y: gear.maxY + 2)
            menu.popUp(positioning: nil, at: point, in: view)
        }
        openMenu = nil

        // Read the final preferences once AppKit has finished tracking the submenu.
        guard players.isConnected else { dismiss(); return }
        if style != settings.style {
            panel?.hide()
            scheduleControls()
        } else if style == .minimal {
            dismiss()
        } else {
            status.update(menuFirst: settings.menuFirst, controlsVisible: controlsVisible)
        }
    }

    func outsideClick(_ event: NSEvent) {
        guard status.contains(event.screenPoint) else {
            if minimalControls == nil { dismiss() }
            return
        }
        // The first primary click starts system tracking. Further clicks aren't forwarded.
        if status.isTracking, event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            handleStatusPress(event)
        }
    }

    @objc private func dismiss() {
        guard players.isConnected || status.isHighlighted || controlsVisible else { return }
        dismissedAt = ProcessInfo.processInfo.systemUptime
        opening?.invalidate()
        opening = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        openMenu?.cancelTrackingWithoutAnimation()
        panel?.hide()
        players.disconnect()
        status.update(menuFirst: settings.menuFirst, controlsVisible: false)
    }
}
