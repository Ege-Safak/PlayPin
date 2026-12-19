import AppKit

// NSMenu consumes keys in its tracking loop, before sendEvent or local monitors.
final class PlayPinApplication: NSApplication {
    override func nextEvent(matching mask: NSEvent.EventTypeMask, until date: Date?,
                            inMode mode: RunLoop.Mode, dequeue: Bool) -> NSEvent? {
        while let event = super.nextEvent(matching: mask, until: date, inMode: mode, dequeue: dequeue) {
            guard dequeue, mode == .eventTracking, event.type == .keyDown,
                  let bar = delegate as? MenuBar, bar.handleMinimalKey(event) else { return event }
        }
        return nil
    }
}

private extension NSEvent {
    @MainActor var screenPoint: NSPoint { window?.convertPoint(toScreen: locationInWindow) ?? locationInWindow }
}

extension Players {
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
}

@MainActor
final class MenuBar: NSObject, NSApplicationDelegate {
    private static let metadataWait = 0.15
    private static let artworkWait = 0.4

    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let players: Players
    private let settings: Settings
    private(set) var openMenu: NSMenu?
    private var opening: Timer?
    private var panel: CardsPanel?
    private var middleMonitors: [Any] = []
    private var lastMiddleDown: TimeInterval?
    private var outsideMonitor: Any?

    init(settings: Settings = Settings(), players: Players = Players()) {
        self.settings = settings
        self.players = players
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.autosaveName = "PlayPin"
        guard let button = status.button else { return }
        button.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Play or pause")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        button.image?.isTemplate = true
        if button.image == nil { button.title = "▶" }
        updateLabel()
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // The system can receive a menu bar click on PlayPin's behalf.
        middleMonitors = [
            NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                self?.handleMiddleClick(event) == true ? nil : event
            },
            NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                self?.handleMiddleClick(event)
            }
        ].compactMap { $0 }
        players.onChange = { [weak self] in self?.playbackChanged() }
        players.onCommandFailure = { failure in
            guard failure == .automationDenied else { NSSound.beep(); return }
            let alert = NSAlert()
            alert.messageText = "Automation access is off"
            alert.informativeText = "Allow PlayPin to control this player in System Settings → Privacy & Security → Automation."
            alert.runModal()
        }

        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dismiss), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        middleMonitors.forEach(NSEvent.removeMonitor)
        middleMonitors.removeAll()
        players.onChange = nil
        dismiss()
        players.update([])
    }

    private func updateLabel() {
        let primary = settings.menuFirst ? "Open playback controls" : "Play or pause"
        status.button?.setAccessibilityLabel("PlayPin, " + primary)
        status.button?.setAccessibilityHelp(settings.menuFirst
            ? "Right-click to play or pause." : "Right-click to open playback controls.")
    }

    private var statusRect: NSRect? {
        guard let button = status.button else { return nil }
        return button.window?.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @discardableResult
    func handleMiddleClick(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2, status.isVisible, statusRect?.contains(event.screenPoint) == true else {
            return false
        }
        // A forwarded copy of the same press must not undo the toggle.
        if event.type == .otherMouseDown, event.timestamp != lastMiddleDown {
            lastMiddleDown = event.timestamp
            players.sendToSystem(.send(.toggle))
        }
        return true
    }

    // Both first open and style changes must be cancellable during the delay.
    private func scheduleControls(after delay: TimeInterval) {
        opening = Timer.scheduledTimer(timeInterval: delay, target: self, selector: #selector(showControls),
                                       userInfo: nil, repeats: false)
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        guard settings.opensControls(rightClick: event?.type == .rightMouseUp, modifiers: event?.modifierFlags ?? []) else {
            players.sendToSystem(.send(.toggle))
            return
        }
        guard !players.isConnected else { dismiss(); return }

        status.button?.highlight(true)
        scheduleControls(after: settings.style == .cards ? Self.artworkWait : Self.metadataWait)
        players.connect()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            self?.outsideClick(at: event.screenPoint)
        }
    }

    private var minimalControls: MinimalControls? { openMenu?.items.first?.view as? MinimalControls }

    fileprivate func handleMinimalKey(_ event: NSEvent) -> Bool {
        minimalControls?.window?.isVisible == true && players.handleShortcut(event, menu: openMenu)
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
        if settings.style == .minimal {
            showMenu(in: button)
        } else if let rect = statusRect, let screen = button.window?.screen {
            if panel == nil {
                panel = CardsPanel(players: players, dismiss: { [weak self] in self?.dismiss() },
                                   showSettings: { [weak self] in self?.showMenu(in: $0) })
            }
            panel?.show(below: rect, on: screen)
        } else {
            dismiss()
        }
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
        updateLabel()
        guard players.isConnected else { return }
        if style != settings.style {
            panel?.hide()
            scheduleControls(after: 0)
        } else if style == .minimal {
            dismiss()
        }
    }

    func outsideClick(at point: NSPoint) {
        // Let the local status-button mouse-up handle the corresponding press.
        if minimalControls == nil, statusRect?.contains(point) != true { dismiss() }
    }

    @objc private func dismiss() {
        opening?.invalidate()
        opening = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        openMenu?.cancelTrackingWithoutAnimation()
        panel?.hide()
        status.button?.highlight(false)
        players.disconnect()
    }
}
