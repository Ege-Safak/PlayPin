import AppKit

// Keep the buttons centered as the enclosing menu grows to fit its settings.
final class MinimalControls: NSView {
    private let previous = MinimalButton(), toggle = MinimalButton(), next = MinimalButton()
    private let players: Players
    private let notice = NSMenuItem.sectionHeader(title: "Start media in a player")
    private let disclosure = MinimalButton()
    private var expansionRequested = false
    private var state: Playback { players.active?.state ?? Playback() }

    override var isFlipped: Bool { true }

    init(players: Players) {
        self.players = players
        super.init(frame: NSRect(x: 0, y: 0, width: 132, height: 60))
        notice.isHidden = true
        autoresizingMask = .width
        let strip = NSView(frame: NSRect(x: bounds.midX - 57, y: 0, width: 114, height: 36))
        strip.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(strip)

        for (index, button) in [previous, toggle, next].enumerated() {
            button.frame = NSRect(x: index * 39, y: 0, width: 36, height: 36)
            button.target = self
            button.action = #selector(pressed(_:))
            strip.addSubview(button)
        }
        disclosure.frame = NSRect(x: 6, y: 40, width: bounds.width - 12, height: 20)
        disclosure.autoresizingMask = .width
        disclosure.setSymbol("chevron.down", label: "Show PlayPin Settings", size: 10)
        disclosure.target = self
        disclosure.action = #selector(expand)
        addSubview(disclosure)
        update()
    }

    required init?(coder: NSCoder) { fatalError("Use init(players:)") }

    func show(_ menu: NSMenu, below view: NSView) {
        menu.insertItem(.separator(), at: 0)
        let settings = menu.items
        for item in settings {
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = !item.keyEquivalent.isEmpty
        }
        let header = NSMenuItem()
        header.view = self
        menu.insertItem(header, at: 0)
        menu.insertItem(notice, at: 1)

        // With only the header visible, the rest of the height is menu padding.
        // AppKit positions the content. Leave one point above the outer edge, as in Cards.
        let offset = (menu.size.height - bounds.height) / 2 + 1

        // Center each presentation at its natural width. Confining the menu
        // to the header's width also clips the Player Style submenu.
        func present() {
            let rtl = view.userInterfaceLayoutDirection == .rightToLeft
            let point = NSPoint(x: view.bounds.midX + (rtl ? 1 : -1) * menu.size.width / 2,
                                y: view.isFlipped ? view.bounds.maxY + offset : view.bounds.minY - offset)
            menu.popUp(positioning: nil, at: point, in: view)
        }

        present()
        guard expansionRequested, players.isConnected else { return }
        disclosure.isHidden = true
        setFrameSize(NSSize(width: bounds.width, height: 36))
        for item in settings { item.isHidden = false }
        present()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !disclosure.isHidden else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: 12, y: 39, width: bounds.width - 24, height: 1).fill()
    }

    @objc private func expand() {
        expansionRequested = true
        enclosingMenuItem?.menu?.cancelTrackingWithoutAnimation()
    }

    @objc private func pressed(_ button: MinimalButton) {
        guard let command = state.resolved(button.command) else { return }
        notice.isHidden = true
        players.sendToSystem(command) { [weak self] in self?.notice.isHidden = false }
    }

    func update() {
        let state = self.state
        previous.configure(state.skipButton(forward: false))
        toggle.configure(state.toggleButton, size: 16)
        next.configure(state.skipButton(forward: true))
    }
}

private final class MinimalButton: NSButton {
    private(set) var command: MediaCommand?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        imageScaling = .scaleNone
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func configure(_ control: Playback.Control, size: CGFloat = 12.25) {
        command = control.command
        isEnabled = command != nil
        setSymbol(control.symbol, label: control.label, size: size)
    }

    func setSymbol(_ symbol: String, label: String, size: CGFloat) {
        guard title != label else { return }
        title = label
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .bold))
        image?.isTemplate = true
        imagePosition = .imageOnly
        setAccessibilityLabel(title)
    }

    override func mouseEntered(with event: NSEvent) { contentTintColor = .controlAccentColor }
    override func mouseExited(with event: NSEvent) { contentTintColor = nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { contentTintColor = nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        if contentTintColor != nil || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.13 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        cell?.drawInterior(withFrame: bounds.offsetBy(dx: 0, dy: -0.5), in: self)
    }

    // NSMenu can consume mouse-up inside its tracking loop. Track explicitly
    // so releasing outside cancels and repeated clicks leave the menu open.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        highlight(true)
        defer { highlight(false) }
        while self.window === window {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                until: Date(timeIntervalSinceNow: 0.25), inMode: .eventTracking, dequeue: true) else {
                if NSEvent.pressedMouseButtons & 1 == 0 { return }
                continue
            }
            let inside = next.windowNumber == window.windowNumber &&
                bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp {
                if inside && isEnabled && self.window === window { sendAction(action, to: target) }
                return
            }
            highlight(inside)
        }
    }
}
