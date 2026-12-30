import AppKit
import SwiftUI

// The system window shadow adds a hard keyline. Draw just the soft part
// outside the glass so the shadow cannot darken the material underneath.
private final class CardShadow: NSView {
    static let padding: CGFloat = 32
    private static let topFade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                            colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray,
                                            locations: nil)

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: Self.padding, dy: Self.padding)
        let card = CardsPanel.outline(in: rect)
        let outside = NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width, height: rect.maxY))
        outside.append(card)
        outside.windingRule = .evenOdd
        NSGraphicsContext.saveGraphicsState()
        outside.addClip()

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 20
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.set()
        NSColor.black.setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Fade only the top corners so the shadow has no hard edge below the menu bar.
        guard let context = NSGraphicsContext.current?.cgContext, let fade = Self.topFade else { return }
        context.saveGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(fade, start: CGPoint(x: 0, y: rect.maxY),
                                   end: CGPoint(x: 0, y: rect.maxY - 12), options: [])
        context.restoreGState()
    }
}

private final class CardHost: NSHostingView<CardStack> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class CardsPanel: NSPanel {
    private let players: Players
    private let dismiss: () -> Void
    private let showSettings: (NSView) -> Void
    private let backdrop = NSVisualEffectView()
    private let scroll = NSScrollView()
    private var maxHeight: CGFloat = 0
    // Keep the shadow outside the panel's hit area, including at the menu bar.
    private let shadow = NSWindow.menuOverlay()

    init(players: Players, dismiss: @escaping () -> Void, showSettings: @escaping (NSView) -> Void) {
        self.players = players
        self.dismiss = dismiss
        self.showSettings = showSettings
        super.init(contentRect: NSRect(origin: .zero, size: PlayerCard.size),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        contentView = nil
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        appearance = NSAppearance(named: .darkAqua)
        configureMenuWindow()
        shadow.contentView = CardShadow()

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.maskImage = Self.backdropMask
        backdrop.addSubview(scroll)

        scroll.drawsBackground = false
        // The material mask does not clip scrolling subviews.
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = PlayerCard.cornerRadius
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
    }

    static func outline(in rect: NSRect) -> NSBezierPath {
        let shape = RoundedRectangle(cornerRadius: PlayerCard.cornerRadius, style: .continuous)
        return NSBezierPath(cgPath: shape.path(in: rect).cgPath)
    }

    private static let backdropMask: NSImage = {
        let radius = PlayerCard.cornerRadius
        let inset = radius * 2 // Include the entire continuous curve in each cap.
        let side = inset * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            CardsPanel.outline(in: rect).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        return mask
    }()

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown, event.buttonNumber == 2, let host = scroll.documentView {
            let point = host.convert(event.locationInWindow, from: nil)
            guard host.visibleRect.contains(point) else { return }
            let index = Int(point.y / PlayerCard.size.height)
            guard players.cards.indices.contains(index) else { return }
            players.cards[index].togglePlayback()
            return
        }
        // Keep Tab navigation available, but release focus on a mouse click.
        if event.type == .leftMouseDown { makeFirstResponder(nil) }
        if event.type == .keyDown, players.handleShortcut(event, dismiss: dismiss) { return }
        super.sendEvent(event)
    }

    func show(below anchor: NSPoint, on screen: NSScreen) {
        let size = PlayerCard.size
        let x = min(max(anchor.x - size.width / 2, screen.frame.minX + 6),
                    screen.frame.maxX - size.width - 6)
        maxHeight = max(size.height, anchor.y - screen.visibleFrame.minY - 8)
        setFrameTopLeftPoint(NSPoint(x: x.rounded(), y: anchor.y - 1))

        let stack = CardStack(players: players, showSettings: { [weak self] in
            guard let self, let host = scroll.documentView else { return }
            showSettings(host)
            makeFirstResponder(nil)
        }, openPlayer: { [weak self] in self?.openPlayer($0) })
        let view = CardHost(rootView: stack)
        view.sizingOptions = []
        scroll.documentView = view
        contentView = backdrop
        layoutCards(resetScroll: true)
        backdrop.layoutSubtreeIfNeeded()
        players.cardsVisible = true
        makeKeyAndOrderFront(nil)
        addChildWindow(shadow, ordered: .below)
        // AppKit otherwise selects the first SwiftUI button (Settings).
        makeFirstResponder(nil)
    }

    private func openPlayer(_ player: Player) {
        guard let app = player.source, !app.isTerminated else { return }
        dismiss()
        // Ask the player to reopen its window. Activation alone can leave only the menu bar visible.
        guard let url = app.bundleURL else {
            app.activate(options: [])
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if error != nil { app.activate(options: []) }
        }
    }

    func hide() {
        guard contentView != nil else { return }
        players.cardsVisible = false
        removeChildWindow(shadow)
        shadow.orderOut(nil)
        orderOut(nil)
        contentView = nil
        scroll.documentView = nil
    }

    func layoutCards(resetScroll: Bool = false) {
        guard let host = scroll.documentView else { return }
        let size = PlayerCard.size
        let height = CGFloat(players.cards.count) * size.height
        guard resetScroll || height != host.frame.height else { return }
        let visible = min(maxHeight, height)
        let offset = resetScroll ? 0 : scroll.contentView.bounds.minY
        setFrame(NSRect(x: frame.minX, y: frame.maxY - visible, width: size.width, height: visible), display: false)
        scroll.frame = backdrop.bounds
        scroll.hasVerticalScroller = height > visible
        host.frame = NSRect(x: 0, y: 0, width: size.width, height: height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), height - visible)))
        shadow.setFrame(frame.insetBy(dx: -CardShadow.padding, dy: -CardShadow.padding), display: true)
    }
}
