import AppKit

extension NSEvent {
    var isButtonDown: Bool { type == .leftMouseDown || type == .rightMouseDown }
    @MainActor var screenPoint: NSPoint { window?.convertPoint(toScreen: locationInWindow) ?? locationInWindow }
}

// Button actions, menu tracking and the system menu bar all route through here.
@MainActor
final class PlaybackStatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let background = CALayer()
    private var monitors: [Any] = []
    private var lastMiddleDown: TimeInterval?
    private var onPress: ((NSEvent?) -> Void)?

    var button: NSStatusBarButton? { item.button }
    var isVisible: Bool { item.isVisible }

    func install(menuFirst: Bool, onPress: @escaping (NSEvent?) -> Void) {
        self.onPress = onPress
        item.autosaveName = "PlayPin"
        guard let button else { return }
        button.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Play or pause")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        button.image?.isTemplate = true
        if button.image == nil { button.title = "▶" }
        updateLabel(menuFirst: menuFirst)
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceDelegate = self }
        #endif

        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                self?.handleMiddleClick(event) == true ? nil : event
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

    func updateLabel(menuFirst: Bool) {
        guard let button else { return }
        button.setAccessibilityLabel(menuFirst ? "PlayPin, Open playback controls" : "PlayPin, Play or pause")
        button.setAccessibilityHelp(menuFirst
            ? "Right-click to play or pause." : "Right-click to open playback controls.")
    }

    func highlight(_ active: Bool) {
        guard let button else { return }
        button.highlight(active)
        // macOS 27 needs a persistent background for custom popups.
        guard #available(macOS 27, *), active, let content = button.window?.contentView else {
            background.removeFromSuperlayer()
            return
        }
        background.frame = button.convert(content.bounds.insetBy(dx: 0, dy: 3), from: content)
        background.cornerRadius = background.bounds.height / 2
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            background.backgroundColor = NSColor.labelColor.withAlphaComponent(0.15).cgColor
        }
        button.layer?.insertSublayer(background, at: 0)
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
        // End the system press highlight so only popup visibility controls the background.
        session.cancel()
        onPress?(nil)
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {}
}
#endif
