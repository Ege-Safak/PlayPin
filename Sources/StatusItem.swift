import AppKit

extension NSEvent {
    var isButtonDown: Bool { type == .leftMouseDown || type == .rightMouseDown }
    @MainActor var screenPoint: NSPoint { window?.convertPoint(toScreen: locationInWindow) ?? locationInWindow }
}

// Button actions, menu tracking and the system menu bar all route through here.
@MainActor
final class PlaybackStatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var highlight: NSWindow?
    private var monitors: [Any] = []
    private var lastMiddleDown: TimeInterval?
    private var onPress: ((NSEvent?) -> Void)?
    private var onDismiss: (() -> Void)?

    var button: NSStatusBarButton? { item.button }
    var isVisible: Bool { item.isVisible }

    var isTracking: Bool {
        #if compiler(>=6.4)
        if #available(macOS 27, *) { return item.expandedInterfaceSession != nil }
        #endif
        return false
    }

    var isHighlighted: Bool {
        if #available(macOS 27, *) { return isTracking || highlight?.isVisible == true }
        return button?.isHighlighted == true
    }

    func install(menuFirst: Bool, onPress: @escaping (NSEvent?) -> Void, onDismiss: @escaping () -> Void) {
        self.onPress = onPress
        self.onDismiss = onDismiss
        if #available(macOS 27, *) { item.length = 16 }
        item.autosaveName = "PlayPin"
        guard let button else { return }
        button.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Play or pause")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        button.image?.isTemplate = true
        if button.image == nil { button.title = "▶" }
        update(menuFirst: menuFirst, controlsVisible: false)
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])

        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .otherMouseUp]) {
                [weak self] event in
                guard let self else { return event }
                // Don't let button tracking clear a visible panel's highlight on mouse-up.
                if event.isButtonDown { return isHighlighted && handleMenuEvent(event) ? nil : event }
                return handleMiddleClick(event) ? nil : event
            },
            NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                self?.handleMiddleClick(event)
            }
        ].compactMap { $0 }
    }

    func stopMonitoring() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    func update(menuFirst: Bool, controlsVisible: Bool) {
        guard let button else { return }
        button.setAccessibilityLabel(menuFirst ? "PlayPin, Open playback controls" : "PlayPin, Play or pause")
        button.setAccessibilityHelp(menuFirst
            ? "Right-click to play or pause." : "Right-click to open playback controls.")

        guard #available(macOS 27, *) else { button.highlight(controlsVisible); return }
        #if compiler(>=6.4)
        if !controlsVisible { item.expandedInterfaceSession?.cancel() }
        item.expandedInterfaceDelegate = menuFirst || controlsVisible ? self : nil
        #endif

        if controlsVisible { showHighlight(for: button) }
        else { highlight?.orderOut(nil) }
    }

    private func showHighlight(for button: NSStatusBarButton) {
        guard highlight?.isVisible != true, let frame = button.window?.frame else { return }
        // The native highlight extends 2 pt beyond each edge of the status item window.
        let rect = frame.insetBy(dx: -2, dy: max(2, (frame.height - 24) / 2))
        if highlight == nil { highlight = .menuOverlay() }
        guard let highlight, let content = highlight.contentView else { return }
        highlight.setFrame(rect, display: false)
        content.wantsLayer = true
        content.layer?.cornerRadius = rect.height / 2
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            // AppKit already supplies about 12% during native tracking. Right-click starts clear.
            let opacity: CGFloat = isTracking ? 0.03 : 0.15
            content.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(opacity).cgColor
        }
        highlight.orderFrontRegardless()
    }

    func contains(_ point: NSPoint) -> Bool {
        // SystemUIServer forwards clicks anywhere in the item's padding to its center.
        guard isVisible, let window = button?.window else { return false }
        return NSMouseInRect(point, window.frame, false)
    }

    @objc private func clicked() { onPress?(NSApp.currentEvent) }

    @discardableResult
    func handleMiddleClick(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2, contains(event.screenPoint) else { return false }
        // A forwarded copy of the same press must not undo the toggle.
        if event.type == .otherMouseDown, event.timestamp != lastMiddleDown {
            lastMiddleDown = event.timestamp
            onPress?(event)
        }
        return true
    }

    func handleMenuEvent(_ event: NSEvent) -> Bool {
        guard event.isButtonDown || event.type == .leftMouseUp || event.type == .rightMouseUp,
              contains(event.screenPoint) else { return false }
        // Consume the system copy and long-press release. Only act on the button's press.
        if event.isButtonDown, event.window === button?.window { onPress?(event) }
        return true
    }
}

#if compiler(>=6.4)
@available(macOS 27, *)
extension PlaybackStatusItem: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        // Clear any full-strength highlight before native tracking takes over.
        highlight?.orderOut(nil)
        onPress?(nil)
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        onDismiss?()
    }
}
#endif
