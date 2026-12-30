import SwiftUI

@MainActor
final class MenuTests {
    let app = PlayPinApplication.shared
    let remote = TestRemote()
    let suite = "PlayPin.MenuTests." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    lazy var settings = Settings(defaults: defaults)
    lazy var menu = MenuBar(settings: settings, remote: remote)
    lazy var button = menu.status.button!
    lazy var anchor = button.window!
    lazy var center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    lazy var panel = app.windows.compactMap { $0 as? CardsPanel }.first { $0.isVisible }!
    lazy var shadow = panel.childWindows!.first!
    var scroll: NSScrollView { panel.contentView!.subviews.compactMap { $0 as? NSScrollView }.first! }

    let one = Playback(target: "1:test:", primary: true, title: "One", artist: "Test", appID: "test",
                       pid: 1, artwork: NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)!.tiffRepresentation!,
                       playing: true, duration: 146, elapsed: 64)
    let two = Playback(target: "2:music:", title: "Two", artist: "Test", appID: "test.audio",
                       pid: 2, duration: 198, elapsed: 31,
                       appControl: AppControl(events: [.toggle: "testTogl", .next: "testNext", .previous: "testPrev"],
                                                     position: "time"))

    func run() {
        app.setActivationPolicy(.accessory)
        remote.sessions = [one]
        precondition(Settings(defaults: defaults).style == .minimal)
        defaults.set("classic", forKey: "playerStyle")
        precondition(settings.style == .minimal && settings.menuFirst)
        precondition(defaults.string(forKey: "playerStyle") == "minimal")
        app.delegate = menu
        Task { @MainActor [self] in
            // SystemUIServer positions the status item after AppKit creates its window.
            try? await Task.sleep(for: .milliseconds(450))
            precondition(button.image?.isTemplate == true)
            await checkShortcutsAndOpening()
            await checkReopening()
            await checkFirstFrame()
            await checkArtwork()
            await checkScrubbing()
            await checkTransport()
            await checkMultiplePlayers()
            await checkSettingsAndQuit()
            defaults.removePersistentDomain(forName: suite)
            print("Menu interactions passed.")
            app.terminate(nil)
        }
        app.run()
    }

    func waitUntil(_ ready: () -> Bool, line: UInt = #line) async {
        let deadline = Date(timeIntervalSinceNow: 2)
        while !ready() {
            precondition(Date() < deadline, "Timed out waiting for UI at line \(line)")
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func checkMenuGap(_ window: NSWindow) {
        let barEdge = min(anchor.frame.minY, anchor.screen!.visibleFrame.maxY)
        let gap = barEdge - window.frame.maxY
        precondition(abs(gap - 1) <= 0.5, "Menu gap is \(gap) points")
    }

    func checkPanelCorners(_ panel: NSWindow) {
        // The native shadow draws a hard rim. The separate soft shadow must
        // follow the card stack without extending the clickable region.
        guard let shadow = panel.childWindows?.first else { fatalError("Missing card shadow") }
        precondition(shadow === self.shadow)
        precondition(!panel.hasShadow && !shadow.hasShadow && !panel.isOpaque && !shadow.isOpaque)
        precondition(shadow.isVisible && shadow.ignoresMouseEvents && shadow.frame.contains(panel.frame))
        precondition(shadow.frame.midX == panel.frame.midX && shadow.frame.midY == panel.frame.midY)
        guard let view = shadow.contentView,
              let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Missing shadow view") }
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / view.bounds.width
        let inset = Int((panel.frame.minX - shadow.frame.minX) * scale)
        let center = image.pixelsWide / 2
        precondition(image.colorAt(x: center, y: inset - 1)?.alphaComponent == 0, "Shadow above card")
        for x in [inset - 1, image.pixelsWide - inset] {
            let top = image.colorAt(x: x, y: inset)!.alphaComponent
            let corner = image.colorAt(x: x, y: inset + Int(10 * scale))!.alphaComponent
            let side = image.colorAt(x: x, y: image.pixelsHigh / 2)!.alphaComponent
            precondition(top < corner && corner < side, "Shadow should fade toward the top")
        }
        precondition(image.colorAt(x: center, y: image.pixelsHigh - inset)!.alphaComponent > 0)
        guard let backdrop = panel.contentView as? NSVisualEffectView,
              let mask = backdrop.maskImage, let data = mask.tiffRepresentation,
              let pixels = NSBitmapImageRep(data: data) else { fatalError("Missing window mask") }
        precondition(backdrop.frame.size == panel.frame.size)
        precondition(mask.capInsets.top >= PlayerCard.cornerRadius)
        let x = pixels.pixelsWide - 1, y = pixels.pixelsHigh - 1
        for (i, j) in [(0, 0), (x, 0), (0, y), (x, y)] {
            precondition(pixels.colorAt(x: i, y: j)?.alphaComponent == 0)
        }
        precondition(pixels.colorAt(x: x / 2, y: y / 2)?.alphaComponent == 1)
    }

    enum Popup { case compact, expanded, settings }

    // NSMenu tracks in a nested run loop. Wait for the actual window layout.
    func duringTracking(line: UInt = #line, until check: @escaping @MainActor () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 2)
        let timer = Timer(timeInterval: 0.01, repeats: true) { timer in
            precondition(Date() < deadline, "Timed out waiting for menu at line \(line)")
            if MainActor.assumeIsolated(check) { timer.invalidate() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func inspectMenu(_ expected: Popup, dismiss: Bool = true, line: UInt = #line,
                     check: @escaping @MainActor (NSMenu) -> Void) {
        duringTracking(line: line) { [self] in
            guard let popup = menu.openMenu else { return false }
            if let controls = popup.items.first?.view as? MinimalControls {
                guard let window = controls.window, window.isVisible else { return false }
                let compact = popup.item(withTitle: "Player Style")?.isHidden == true
                guard expected == (compact ? .compact : .expanded),
                      abs(window.frame.width - popup.size.width) <= 1,
                      abs(window.frame.height - popup.size.height) <= 1 else { return false }
                checkMenuGap(window)
            } else if expected != .settings { return false }
            precondition(menu.status.isHighlighted, "Status button lost its highlight during menu tracking")
            check(popup)
            if dismiss { popup.cancelTrackingWithoutAnimation() }
            return true
        }
    }

    func capture(_ window: NSWindow, name: String) {
        if let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
    }

    func compactChevron(in menu: NSMenu) -> NSButton {
        let controls = menu.items[0].view as! MinimalControls
        precondition(menu.items.dropFirst().allSatisfy(\.isHidden))
        let chevron = controls.subviews.compactMap { $0 as? NSButton }.first!
        precondition(!chevron.isHidden && chevron.window != nil)
        precondition(chevron.frame.midX == controls.bounds.midX && chevron.frame.minY >= 36)
        return chevron
    }

    func checkMinimal(_ menu: NSMenu) {
        let players = self.menu.players
        let controls = menu.items[0].view as! MinimalControls
        capture(controls.window!, name: "minimal")
        let buttons = controls.subviews[0].subviews.compactMap { $0 as? NSButton }
        precondition(buttons[1].title == "Pause", "The media stream should update during menu tracking")
        precondition(buttons.map(\.title) == ["Previous Track", "Pause", "Next Track"])
        for (index, button) in buttons.enumerated() {
            precondition(button.image?.isTemplate == true && button.imagePosition == .imageOnly && button.isEnabled)
            let frame = controls.convert(button.bounds, from: button)
            precondition(abs(frame.midX - controls.bounds.midX - CGFloat(index - 1) * 39) <= 0.5)
            if index == 1 { press(button, releaseInside: false) }
            press(button, releaseInside: true)
        }
        precondition(remote.commands == [.send(.previous), .send(.toggle), .send(.next)])
        precondition(remote.targets == [nil, nil, nil])
        precondition(buttons[1].title == "Play")
        var paused = remote.sessions[0]
        paused.playing = false
        remote.receive?([paused])
        precondition(buttons[1].title == "Play" && buttons[1].imagePosition == .imageOnly)
        paused.primary = false
        remote.receive?([paused])
        precondition(buttons[1].title == "Play" && players.active == nil)
        remote.receive?([])
        precondition(buttons[1].title == "Play" && buttons[1].isEnabled)
        precondition(!buttons[0].isEnabled && !buttons[2].isEnabled)
        var other = Playback(target: "3:other:", primary: true, title: "Other")
        remote.receive?([paused, other])
        precondition(players.active === players.cards[1] && buttons[1].title == players.cards[1].state.toggleButton.label)
        other.playing = true
        other.commands = [1, 12, 13]
        remote.receive?([other, paused])
        precondition(players.active === players.cards[1] && buttons[1].title == "Pause")
        precondition(buttons.map(\.title) == ["Back 15 seconds", "Pause", "Forward 15 seconds"])
        for button in buttons { press(button, releaseInside: true) }
        precondition(remote.commands.suffix(3) == [.send(.back15), .send(.pause), .send(.forward15)])
        other.commands = [0, 1, 2]
        other.playing = false
        remote.receive?([other, paused])
        other.playing = true
        remote.receive?([other, paused])
        press(buttons[1], releaseInside: true)
        precondition(buttons[1].title == "Play")
        press(buttons[1], releaseInside: true)
        precondition(buttons[1].title == "Pause")
        precondition(remote.commands.suffix(2) == [.send(.pause), .send(.play)])
        precondition(remote.targets.suffix(2).allSatisfy { $0 == nil })
        other.prohibitsSkip = true
        remote.receive?([other, paused])
        precondition(!buttons[0].isEnabled && !buttons[2].isEnabled)
        remote.receive?(remote.sessions)
        remote.commands.removeAll()
        remote.targets.removeAll()
        let chevron = compactChevron(in: menu)
        press(chevron, releaseInside: false)
        precondition(compactChevron(in: menu) === chevron && chevron.isEnabled)
        press(chevron, releaseInside: true)
        precondition(remote.commands.isEmpty)
    }

    func checkQuit(_ menu: NSMenu) {
        let quit = menu.items.last!
        precondition(quit.target === NSApp && quit.action == #selector(NSApplication.terminate(_:)))
        precondition(quit.keyEquivalent == "q" && quit.keyEquivalentModifierMask == .command)
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let title = quit.attributedTitle!
            precondition(title.string == "Quit PlayPin\u{2002}\(version)")
            let color = title.attribute(.foregroundColor, at: title.length - 1, effectiveRange: nil) as? NSColor
            precondition(color == .tertiaryLabelColor)
        } else {
            precondition(quit.title == "Quit PlayPin")
        }
    }

    func checkExpanded(_ menu: NSMenu) {
        let controls = menu.items[0].view as! MinimalControls
        capture(controls.window!, name: "expanded")
        precondition(controls.frame.height == 36)
        let visible = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && $0.view == nil }
        precondition(visible.map(\.title) == settings.makeMenu().items.filter { !$0.isSeparatorItem }.map(\.title))
        let styles = menu.item(withTitle: "Player Style")!.submenu!
        precondition(styles.item(withTitle: "Minimal")?.state == .on)
        precondition(menu.item(withTitle: "Drag to Scrub") == nil)
        precondition(menu.item(withTitle: "Show Menu on Click")?.state == .on)
        checkQuit(menu)

        // Selecting the action directly misses a submenu clipped by the parent.
        let parent = controls.window!
        let before = app.windows.filter(\.isVisible)
        let size = styles.size
        menuKey(115, "\u{f729}", in: parent) // Home
        duringTracking { [self] in
            guard menu.highlightedItem?.submenu === styles else { return false }
            if menu.userInterfaceLayoutDirection == .rightToLeft {
                menuKey(123, "\u{f702}", in: parent)
            } else {
                menuKey(124, "\u{f703}", in: parent)
            }
            return true
        }
        duringTracking { [self] in
            guard menu.highlightedItem?.submenu === styles,
                  let window = app.windows.first(where: {
                      $0.isVisible && !before.contains($0) && abs($0.frame.height - size.height) <= 1
                  }) else { return false }
            precondition(window.frame.width >= size.width - 1, "Player Style submenu was clipped")
            capture(window, name: "player-style")
            menuKey(119, "\u{f72b}", in: window) // End selects Cards
            duringTracking { [self] in
                guard styles.highlightedItem?.title == "Cards" else { return false }
                menuKey(36, "\r", in: window)
                return true
            }
            return true
        }
    }

    func menuKey(_ code: UInt16, _ char: String, in window: NSWindow, repeatKey: Bool = false) {
        let flags: NSEvent.ModifierFlags = code >= 115 ? [.function, .numericPad] : []
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: repeatKey, keyCode: code)!
        app.postEvent(event, atStart: false)
    }

    func checkMinimalKeyboard() async {
        remote.sessions = [one, two]
        for state in [Popup.compact, .expanded] {
            let before = remote.commands.count
            if state == .expanded {
                inspectMenu(.compact, dismiss: false) { [self] popup in
                    press(compactChevron(in: popup), releaseInside: true)
                }
            }
            inspectMenu(state, dismiss: false) { [self] popup in
                let window = popup.items[0].view!.window!
                menuKey(49, " ", in: window)
                menuKey(49, " ", in: window, repeatKey: true)
                duringTracking { [self] in
                    guard remote.commands.count > before else { return false }
                    precondition(menu.openMenu === popup && window.isVisible)
                    var background = one, active = two
                    background.primary = false
                    active.primary = true
                    remote.receive?([background, active])
                    menuKey(123, "\u{f702}", in: window)
                    menuKey(124, "\u{f703}", in: window)
                    menuKey(124, "\u{f703}", in: window, repeatKey: true)
                    menuKey(53, "\u{1b}", in: window)
                    return true
                }
            }
            let starts = remote.streamStarts
            statusClick(right: true)
            await waitUntil { remote.streamStarts > starts && !menu.players.isConnected }
            precondition(menu.openMenu == nil && settings.style == .minimal)
            precondition(!menu.status.isHighlighted, "Escape left the status item highlighted")
            precondition(remote.commands.dropFirst(before) == [.send(.toggle), .seek(26), .seek(31), .seek(36)])
            precondition(remote.targets.dropFirst(before) == [one.target, two.target, two.target, two.target])
        }
        print("Space, repeated five-second seeks and Escape passed in compact and expanded Minimal.")
    }

    func checkMinimalDismissal() async {
        let commandCount = remote.commands.count
        let menuFirst = settings.menuFirst
        defer { defaults.set(menuFirst, forKey: "menuFirst") }
        for right in [true, false] {
            defaults.set(!right, forKey: "menuFirst")
            let starts = remote.streamStarts
            var dismissed = false
            if right {
                inspectMenu(.compact, dismiss: false) { [self] popup in
                    // A held click can end after the popup starts tracking.
                    let release = mouse(.rightMouseUp, in: nil, at: anchor.convertPoint(toScreen: center))
                    app.postEvent(release, atStart: false)
                    duringTracking { [self] in
                        precondition(menu.openMenu === popup && menu.status.isHighlighted)
                        press(compactChevron(in: popup), releaseInside: true)
                        return true
                    }
                }
            }
            inspectMenu(right ? .expanded : .compact, dismiss: !right) { [self] popup in
                if right {
                    // NSMenu sees the system press before the status item receives its own copy.
                    let point = NSPoint(x: anchor.frame.minX + 1, y: anchor.frame.midY)
                    let down = mouse(.rightMouseDown, in: nil, at: point)
                    app.postEvent(down, atStart: false)
                    duringTracking { [self] in
                        precondition(menu.openMenu === popup, "System press dismissed the menu before forwarding")
                        statusClick(right: true)
                        return true
                    }
                } else {
                    // A click queued before tracking ends can arrive after dismissal.
                    statusClick()
                }
                duringTracking { [self] in
                    precondition(remote.streamStarts == starts + 1, "Dismissal click reopened Minimal")
                    dismissed = !menu.players.isConnected
                    return dismissed
                }
            }
            statusClick(right: right)
            await waitUntil { dismissed }
            precondition(!menu.status.isHighlighted && menu.openMenu == nil)
            precondition(remote.commands.count == commandCount)
        }
        print("Repeat and forwarded clicks dismissed Minimal with both click settings.")
    }

    func mouse(_ type: NSEvent.EventType, in window: NSWindow?, at point: NSPoint,
               flags: NSEvent.ModifierFlags = [], clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1)!
    }

    // performClick skips the NSMenu tracking path. Exercise a drag outside
    // the button, releasing either there or back inside its hit area.
    func press(_ button: NSButton, releaseInside: Bool) {
        let window = button.window!
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = NSPoint(x: center.x + button.bounds.width / 2 + 3, y: center.y)
        NSApp.postEvent(mouse(.leftMouseUp, in: window, at: releaseInside ? center : outside), atStart: true)
        NSApp.postEvent(mouse(.leftMouseDragged, in: window, at: outside), atStart: true)
        button.mouseDown(with: mouse(.leftMouseDown, in: window, at: center))
        precondition(!button.isHighlighted)
    }

    func checkKeyboard(target: String?) {
        let before = remote.commands.count
        for code: UInt16 in [49, 123, 124] {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            panel.sendEvent(event)
        }
        precondition(remote.commands.dropFirst(before) == [.send(.pause), .seek(94), .seek(99)])
        precondition(remote.targets.dropFirst(before).allSatisfy { $0 == target })
    }

    func statusClick(right: Bool = false, flags: NSEvent.ModifierFlags = []) {
        let events: [NSEvent.EventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in events {
            app.postEvent(mouse(type, in: anchor, at: center, flags: flags), atStart: false)
        }
    }

    func middle(_ window: NSWindow, point: NSPoint) {
        for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
            let cg = mouse(type, in: window, at: point).cgEvent!
            cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            let middleEvent = NSEvent(cgEvent: cg)!
            precondition(middleEvent.buttonNumber == 2)
            app.postEvent(middleEvent, atStart: false)
        }
    }

    func click(x: CGFloat, y: CGFloat, dragTo: CGFloat? = nil, clickCount: Int = 1) {
        var events: [(NSEvent.EventType, CGFloat)] = [(.leftMouseDown, x)]
        if let dragTo { events.append((.leftMouseDragged, dragTo)) }
        events.append((.leftMouseUp, dragTo ?? x))
        for (type, x) in events {
            let point = NSPoint(x: x, y: panel.frame.height - y)
            app.postEvent(mouse(type, in: panel, at: point, clickCount: clickCount), atStart: false)
        }
    }

    func checkShortcutsAndOpening() async {
        checkSystemMiddleClick()
        middle(anchor, point: center)
        statusClick(right: true)
        statusClick(flags: .control)
        await waitUntil { remote.commands.count >= 3 }
        precondition(!menu.status.isHighlighted, "Playback shortcuts should leave the closed status item inactive")
        precondition(remote.commands == [.send(.toggle), .send(.toggle), .send(.toggle)])
        precondition(remote.targets == [nil, nil, nil] && remote.receive == nil)
        remote.commands.removeAll()
        remote.targets.removeAll()
        var minimalPlayer: Player?
        inspectMenu(.compact, dismiss: false) { [self] popup in
            precondition(!app.windows.contains { $0 is CardsPanel })
            let compact = popup.items[0].view!.window!.frame
            checkMinimal(popup)
            minimalPlayer = menu.players.active
            inspectMenu(.expanded, dismiss: false) { [self] expanded in
                precondition(expanded === popup && menu.players.active === minimalPlayer)
                checkExpanded(expanded)
                let full = expanded.items[0].view!.window!.frame
                precondition(full.width > compact.width && full.height > compact.height)
                precondition(full.maxY == compact.maxY, "Expansion moved the top of the menu")
                if let screen = anchor.screen, screen.frame.insetBy(dx: full.width / 2 + 12, dy: 0)
                    .contains(NSPoint(x: compact.midX, y: compact.midY)) {
                    precondition(abs(full.midX - compact.midX) <= 1, "Expansion moved the playback controls")
                }
            }
        }
        statusClick()
        await waitUntil { app.windows.contains { $0 is CardsPanel && $0.isVisible } }
        precondition(Settings(defaults: defaults).style == .cards)
        precondition(remote.commands.isEmpty, "Opening Player Style should not seek")
        precondition(remote.streamStarts == 1 && menu.players.active === minimalPlayer)
        print("Minimal transport, live playback state, menu style selection and status shortcuts passed.")
        precondition(panel.frame.size == PlayerCard.size)
    }

    func checkSystemMiddleClick() {
        // A mouse event delivered to the system menu bar has screen coordinates
        // and no PlayPin window. Never post the simulated click to the system.
        func press(_ point: NSPoint, button: CGMouseButton = .center) -> NSEvent {
            let location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
            let cg = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                             mouseCursorPosition: location, mouseButton: button)!
            return NSEvent(cgEvent: cg)!
        }
        let point = anchor.convertPoint(toScreen: center)
        let click = press(point)
        precondition(click.window == nil)
        precondition(!menu.status.handleMiddleClick(press(NSPoint(x: point.x + 40, y: point.y))))
        precondition(!menu.status.handleMiddleClick(press(point, button: CGMouseButton(rawValue: 3)!)))
        precondition(menu.status.handleMiddleClick(click) && menu.status.handleMiddleClick(click))
        precondition(remote.commands == [.send(.toggle)] && remote.targets == [nil])
        precondition(!menu.players.isConnected)
        remote.commands.removeAll()
        remote.targets.removeAll()
    }

    func checkReopening() async {
        let minimalPlayer = menu.players.active
        let rect = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        print("Menu button \(rect), card \(panel.frame), display \(String(describing: panel.screen?.frame)), key \(panel.isKeyWindow)")
        checkPanelCorners(panel)
        precondition(menu.status.isHighlighted)
        checkMenuGap(panel)
        let cover = menu.players.active!.cover!
        let obsolete = remote.receive!
        let icon = NSPoint(x: rect.midX, y: rect.midY)
        // macOS forwards a press in the status item's padding to the button's center.
        menu.outsideClick(mouse(.leftMouseDown, in: nil, at: NSPoint(x: anchor.frame.minX + 1, y: icon.y)))
        precondition(panel.isVisible && menu.status.isHighlighted, "Status item padding was treated as an outside click")
        statusClick()
        await waitUntil { !panel.isVisible }
        precondition(!menu.status.isHighlighted)
        precondition(!menu.players.isConnected && remote.streamStarts == 1)
        precondition(!shadow.isVisible && shadow.parent == nil)
        precondition(menu.players.active?.cover === cover && menu.players.active?.state.playing == true)
        remote.autoPublish = false
        statusClick()
        await waitUntil { remote.streamStarts == 2 }
        precondition(!panel.isVisible && remote.streamStarts == 2)
        precondition(!menu.status.isHighlighted, "Waiting for metadata should not highlight the status item")
        obsolete([])
        // Outlast the old fallback even when the system isn't tracking the status item.
        try? await Task.sleep(for: .milliseconds(200))
        precondition(!panel.isVisible, "Cards exposed the previous session before the first reply")
        precondition(menu.players.active === minimalPlayer)
        var metadata = one
        metadata.artwork = nil
        metadata.artworkPending = true
        remote.receive?([])
        precondition(menu.players.awaitingSnapshot && !panel.isVisible)
        remote.receive?([metadata])
        await waitUntil { panel.isVisible }
        precondition(menu.players.active?.cover === cover, "An initial queue gap discarded the same-track cover")
        remote.receive?([one])
        remote.receive?([metadata])
        precondition(menu.players.active?.cover === cover)
        metadata.duration += 0.01
        metadata.elapsed = 100
        metadata.isLoading = true
        metadata.artwork = Data()
        remote.receive?([metadata])
        precondition(menu.players.active?.cover === cover, "Seeking must not flash the placeholder")
        metadata = one
        metadata.artwork = nil
        menu.outsideClick(mouse(.leftMouseDown, in: nil, at: NSPoint(x: rect.minX - 60, y: rect.midY)))
        precondition(!panel.isVisible && !menu.status.isHighlighted)
        statusClick()
        await waitUntil { menu.players.isConnected }
        metadata.title = "Different track"
        metadata.playing = false
        metadata.duration = 0
        let start = ContinuousClock.now
        remote.receive?([metadata, two])
        await waitUntil { panel.isVisible }
        precondition(start.duration(to: .now) < .milliseconds(125), "Cards waited for missing artwork")
        precondition(menu.players.active?.cover == nil && menu.status.isHighlighted)
        precondition(panel.frame.height == PlayerCard.size.height * 2)
        metadata.artwork = one.artwork
        remote.receive?([metadata])
        precondition(panel.isVisible && menu.players.active?.cover != nil && menu.players.active?.state.playing == false)
        precondition(menu.status.isHighlighted)
        statusClick()
        await waitUntil { !panel.isVisible }
        statusClick()
        await waitUntil { menu.players.isConnected }
        menu.outsideClick(mouse(.leftMouseDown, in: nil, at: icon))
        statusClick()
        remote.autoPublish = true
        try? await Task.sleep(for: .milliseconds(200))
        precondition(!panel.isVisible && !menu.status.isHighlighted, "A second press must cancel even a pending open")
        statusClick()
        await waitUntil { panel.isVisible }
        precondition(panel.isVisible && menu.players.active?.state.playing == true)
        print("One shared stream, primary changes, delayed artwork, repeat click, outside click and cancelled open passed.")
    }

    func checkFirstFrame() async {
        remote.autoPublish = false
        defer { remote.autoPublish = true }
        func reopen() async {
            statusClick()
            await waitUntil { !panel.isVisible }
            statusClick()
            await waitUntil { menu.players.isConnected }
        }

        await reopen()
        remote.receive?([])
        await waitUntil { panel.isVisible }
        precondition(menu.players.active?.state.hasPlayer == false)

        await reopen()
        try? await Task.sleep(for: .milliseconds(200))
        precondition(!panel.isVisible, "The last empty session flashed Not Playing")
        var pending = two
        pending.artworkPending = true
        let ready = ContinuousClock.now
        remote.receive?([one, pending])
        await waitUntil { panel.isVisible }
        precondition(ready.duration(to: .now) < .milliseconds(75), "A background cover delayed the active card")
        precondition(menu.players.cards[0].cover != nil && menu.players.cards[1].cover == nil)
        let host = scroll.documentView
        pending.artworkPending = false
        pending.artwork = one.artwork
        remote.receive?([one, pending])
        precondition(scroll.documentView === host && panel.frame.height == 2 * PlayerCard.size.height)
        precondition(menu.players.cards[1].cover != nil)

        await reopen()
        var missing = one
        missing.title = "Another track"
        missing.artwork = nil
        missing.artworkPending = true
        let start = ContinuousClock.now
        remote.receive?([missing])
        await waitUntil { panel.isVisible }
        precondition(start.duration(to: .now) < .milliseconds(125), "A pending cover held up Cards")
        precondition(menu.players.active?.cover == nil && menu.players.active?.state.title == missing.title)

        await reopen()
        let starts = remote.streamStarts
        let failed = remote.receive!
        failed(nil)
        await waitUntil { remote.streamStarts == starts + 1 }
        failed([two])
        precondition(menu.players.awaitingSnapshot && !panel.isVisible)
        remote.receive?([one, two])
        await waitUntil { panel.isVisible }
        let active = menu.players.active!
        let hostAfterRestart = scroll.documentView
        remote.receive?(nil)
        await waitUntil { remote.streamStarts == starts + 2 }
        precondition(menu.players.active === active && scroll.documentView === hostAfterRestart)
        remote.receive?([one, two])
        precondition(menu.players.cards.count == 2 && menu.players.active === active)
        remote.receive?(nil)
        await waitUntil { menu.players.active?.unavailable == true }
        precondition(panel.isVisible && remote.streamStarts == starts + 2)
        await reopen()
        remote.receive?(nil)
        await waitUntil { remote.streamStarts == starts + 4 }
        remote.receive?(nil)
        panel.cancelOperation(nil)
        try? await Task.sleep(for: .milliseconds(350))
        precondition(!menu.players.isConnected && remote.streamStarts == starts + 4, "Dismissal restarted the helper")
        statusClick()
        await waitUntil { menu.players.isConnected }
        remote.receive?([one])
        await waitUntil { panel.isVisible }
        await checkTrackChanges()
        print("Fresh Cards on reopen, pending background artwork, missing covers and stream failure passed.")
    }

    func checkTrackChanges() async {
        let card = menu.players.active!
        let original = card.cover!
        let commands = remote.commands.count
        var partial = one
        partial.title = ""
        remote.receive?([partial])
        precondition(card.details.title == one.title, "A title gap flashed the source name")
        partial.artwork = nil
        remote.receive?([partial])
        partial.title = one.title
        remote.receive?([partial])
        precondition(card.cover === original, "A brief title gap lost the current cover")
        remote.receive?([])
        try? await Task.sleep(for: .milliseconds(40))
        precondition(menu.players.cards.first === card && card.cover === original)
        card.togglePlayback()
        precondition(remote.commands.count == commands, "A disappearing card sent a command")

        var next = one
        next.title = "New title"
        next.artwork = nil
        next.artworkPending = true
        remote.receive?([next])
        precondition(menu.players.active === card && card.state.title == next.title)
        precondition(card.details.title == one.title && card.cover === original)
        remote.receive?([next])
        precondition(card.details.title == one.title && card.cover === original)
        next.artwork = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: nil)!.tiffRepresentation!
        next.artworkPending = false
        remote.receive?([next])
        precondition(card.details.title == next.title && card.cover != nil && card.cover !== original)
        try? await Task.sleep(for: .milliseconds(100))
        precondition(menu.players.active === card && card.details.title == next.title && card.cover != nil)

        next.title = "Without artwork"
        next.artwork = nil
        remote.receive?([next])
        await waitUntil { card.details.title == next.title }
        precondition(card.cover == nil, "A new title inherited the previous cover")
        remote.receive?([])
        await waitUntil { menu.players.active?.state.hasPlayer == false }
        remote.receive?([one])
        print("Queue gaps, detached controls and matching title and artwork passed.")
    }

    func checkArtwork() async {
        // Exercise dismissal with a focused control, as when keyboard
        // navigation is enabled in macOS.
        let host = scroll.documentView as! NSHostingView<CardStack>
        precondition(host.isFlipped)
        precondition(panel.firstResponder === panel, "Opening Cards must not select the gear")
        panel.selectNextKeyView(nil)
        var inspected = false
        inspectMenu(.settings) { [self] gear in
            checkQuit(gear)
            precondition(gear.item(withTitle: "Player Style") != nil)
            inspected = true
        }
        click(x: 266, y: 15)
        await waitUntil { inspected && menu.openMenu == nil }
        precondition(panel.firstResponder === panel, "Settings kept focus")

        // Count activations without bringing a real source app forward.
        let originalStack = host.rootView
        var opened = 0
        host.rootView = CardStack(players: originalStack.players, showSettings: {
            fatalError("Settings intercepted a click in the text area")
        }) { _ in
            opened += 1
        }
        try? await Task.sleep(for: .milliseconds(80))
        // Title, artist, whitespace, gap and clipped corner are inert.
        for (x, y) in [(95, 36), (95, 52), (177, 44), (256, 43), (266, 30), (74, 43), (17, 17), (15, 43)] {
            click(x: CGFloat(x), y: CGFloat(y))
        }
        try? await Task.sleep(for: .milliseconds(120))
        precondition(opened == 0, "A click outside the artwork opened the source")
        click(x: 42, y: 43)
        await waitUntil { opened == 1 }
        var paused = one
        paused.playing = false
        remote.receive?([paused])
        try? await Task.sleep(for: .milliseconds(300))
        click(x: 19, y: 43)
        click(x: 43, y: 43)
        try? await Task.sleep(for: .milliseconds(120))
        precondition(opened == 2, "Only the visible paused cover should open the source")
        remote.receive?([one])
        try? await Task.sleep(for: .milliseconds(300))
        click(x: 17, y: 43)
        await waitUntil { opened == 3 }
        host.rootView = originalStack
        print("Panel focus, settings dismissal and artwork-only source activation passed.")
    }

    func checkTransport() async {
        let initial = remote.commands.count
        for (index, x) in [68.0, 143.0, 218.0].enumerated() {
            click(x: x, y: 126.5)
            await waitUntil { remote.commands.count > initial + index }
            if index == 1 {
                let card = menu.players.active!
                precondition(card.artworkPaused && card.state.playing, "Cover waited for playback confirmation")
                await waitUntil { !card.artworkPaused } // The simulated player never acknowledged Pause.
            }
        }
        click(x: 139.5, y: 89.5)
        await waitUntil { remote.commands.count >= initial + 4 }
        let expected: [MediaCommand] = [.send(.previous), .send(.toggle), .send(.next)]
        precondition(Array(remote.commands.dropFirst(initial).prefix(3)) == expected)
        guard case .seek(let time) = remote.commands.last, abs(time - 73) <= 1 else {
            fatalError("Scrubber click missed")
        }
        click(x: 70, y: 89.5, dragTo: 185.75)
        await waitUntil { remote.commands.count >= initial + 5 }
        guard case .seek(let target) = remote.commands.last, abs(target - 109.5) <= 1 else {
            fatalError("Scrubber drag missed")
        }
        var playing = one
        playing.commands = [0, 1, 2, 4, 5, 24]
        remote.receive?([playing])
        let before = remote.commands.count
        click(x: 143, y: 126.5)
        click(x: 143, y: 126.5, clickCount: 2)
        await waitUntil { remote.commands.count >= before + 2 }
        precondition(remote.commands.dropFirst(before) == [.send(.pause), .send(.play)])
        precondition(remote.targets.dropFirst(before).allSatisfy { $0 == one.target })
    }

    func checkScrubbing() async {
        let title = "Drag to Scrub"
        func toggle(_ enabled: Bool) async {
            inspectMenu(.settings) { menu in
                precondition(menu.item(withTitle: title)?.state == (enabled ? .off : .on))
                menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
            }
            click(x: 266, y: 15)
            await waitUntil { settings.scrubFromCurrent == enabled && menu.openMenu == nil }
            let reopened = Settings(defaults: UserDefaults(suiteName: suite)!)
            precondition(reopened.makeMenu().item(withTitle: title)?.state == (enabled ? .on : .off))
        }

        precondition(settings.scrubFromCurrent)
        var paused = one
        paused.playing = false
        remote.receive?([paused])
        let before = remote.commands.count
        click(x: 215, y: 89.5)
        // A playback update mid-drag must not move the starting point.
        func scrub(_ type: NSEvent.EventType, x: CGFloat) {
            let point = NSPoint(x: x, y: panel.frame.height - 89.5)
            app.postEvent(mouse(type, in: panel, at: point), atStart: false)
        }
        scrub(.leftMouseDown, x: 60)
        scrub(.leftMouseDragged, x: 85)
        try? await Task.sleep(for: .milliseconds(80))
        paused.elapsed = 70
        remote.receive?([paused])
        try? await Task.sleep(for: .milliseconds(80))
        precondition(remote.commands.count == before, "A click or drag preview sent a seek")
        // One quarter of the bar moves 36.5 seconds regardless of the press location.
        scrub(.leftMouseDragged, x: 106.25)
        scrub(.leftMouseUp, x: 106.25)
        click(x: 220, y: 89.5, dragTo: 173.75)
        click(x: 215, y: 89.5, dragTo: 55)
        click(x: 55, y: 89.5, dragTo: 265)
        await waitUntil { remote.commands.count >= before + 4 }
        let seeks = remote.commands.dropFirst(before)
        precondition(seeks == [.seek(100.5), .seek(64), .seek(0), .seek(146)], "Unexpected seeks \(seeks)")

        scrub(.leftMouseDown, x: 60)
        scrub(.leftMouseDragged, x: 85)
        try? await Task.sleep(for: .milliseconds(80))
        paused.title = "New track"
        remote.receive?([paused])
        try? await Task.sleep(for: .milliseconds(80))
        scrub(.leftMouseUp, x: 106.25)
        await toggle(false)
        precondition(remote.commands.count == before + 4, "A drag sought into the next track")
        click(x: 139.5, y: 89.5)
        await waitUntil { remote.commands.last == .seek(73) }
        await toggle(true)
        await toggle(false)
        remote.receive?([one])
        print("Cards-only scrubbing, click suppression, drag limits and jump mode passed.")
    }

    func checkMultiplePlayers() async {
        let host = scroll.documentView as! NSHostingView<CardStack>
        let original = panel.frame
        remote.sessions = [one, two]
        remote.receive?(remote.sessions)
        try? await Task.sleep(for: .milliseconds(110))
        precondition(panel.frame.height == original.height * 2 && panel.frame.maxY == original.maxY)
        precondition(scroll.documentView === host && host.rootView.players.cards.count == 2)
        checkPanelCorners(panel)
        precondition(menu.players.cards.allSatisfy { !$0.showTotal })
        let background = menu.players.cards[1]
        remote.receive?([one])
        remote.receive?([one, two])
        precondition(menu.players.cards[1] === background, "A background queue gap recreated the card")
        let countBeforeTime = remote.commands.count
        click(x: 254, y: 247.5)
        await waitUntil { menu.players.cards.last?.showTotal == true }
        precondition(settings.totalTimeApps == ["test.audio"])
        precondition(menu.players.cards.map(\.showTotal) == [false, true] && remote.commands.count == countBeforeTime)
        remote.receive?([two, one])
        precondition(menu.players.cards.map(\.state.title) == ["One", "Two"])
        middle(panel, point: NSPoint(x: 90, y: 85))
        await waitUntil { remote.commands.last == .send(.toggle) }
        precondition(remote.commands.last == .send(.toggle) && remote.targets.last == two.target)
        click(x: 218, y: 284.5)
        await waitUntil { remote.commands.last == .send(.next) }
        precondition(remote.commands.last == .send(.next) && remote.targets.last == two.target)
        click(x: 139.5, y: 247.5)
        await waitUntil { remote.commands.last == .seek(99) }
        precondition(remote.commands.last == .seek(99) && remote.targets.last == two.target,
                     "Second card seek got \(String(describing: remote.commands.last)) for \(String(describing: remote.targets.last))")
        click(x: 254, y: 247.5)
        await waitUntil { !menu.players.cards[1].showTotal }
        precondition(settings.totalTimeApps.isEmpty)
        var web = Playback(target: "3:browser:", primary: true, selectable: true, title: "Web media", appID: "browser",
                           pid: 3, duration: 198, commands: [0, 1, 2, 24])
        var inactive = one
        inactive.primary = false
        remote.receive?([inactive, web])
        try? await Task.sleep(for: .milliseconds(90))
        let beforeWeb = remote.commands.count
        click(x: 218, y: 284.5) // Seekable video with no playlist.
        click(x: 143, y: 284.5)
        click(x: 139.5, y: 247.5)
        await waitUntil { remote.commands.count >= beforeWeb + 3 }
        precondition(remote.commands.suffix(3) == [.seek(15), .send(.play), .seek(99)])
        precondition(remote.targets.suffix(3).allSatisfy { $0 == web.target })
        // Keyboard shortcuts always address the active card, here the second.
        checkKeyboard(target: web.target)
        let beforeInactive = remote.commands.count
        web.primary = false
        web.elapsed = 99
        remote.receive?([one, web])
        try? await Task.sleep(for: .milliseconds(70))
        click(x: 68, y: 284.5)
        click(x: 143, y: 284.5)
        click(x: 139.5, y: 247.5)
        middle(panel, point: NSPoint(x: 90, y: 85))
        await waitUntil { remote.commands.count >= beforeInactive + 4 }
        precondition(remote.commands.suffix(4) == [.seek(84), .send(.play), .seek(99), .send(.pause)])
        precondition(remote.targets.suffix(4).allSatisfy { $0 == web.target })
        web.selectable = false
        remote.receive?([one, web])
        try? await Task.sleep(for: .milliseconds(70))
        click(x: 143, y: 284.5)
        middle(panel, point: NSPoint(x: 90, y: 85))
        try? await Task.sleep(for: .milliseconds(70))
        precondition(remote.commands.count == beforeInactive + 4, "Unroutable commands must not hit the active app")
        print("Browser controls across primary changes and unroutable session protection passed.")
        remote.receive?([one])
        await waitUntil { panel.frame == original }
        checkPanelCorners(panel)
        var overflow = (1...10).map { Playback(target: String($0), title: "Card \($0)") }
        overflow.append(two)
        remote.receive?(overflow)
        precondition(panel.frame.height < host.frame.height && menu.players.cards.count == overflow.count)
        checkMenuGap(panel)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: host.frame.height - panel.frame.height))
        let beforeScroll = remote.commands.count
        middle(panel, point: NSPoint(x: 90, y: 85))
        await waitUntil { remote.commands.count > beforeScroll }
        precondition(remote.targets.last == two.target, "Middle-click ignored the scroll offset")
        print("Time button, card middle-click, source targeting, stack resizing and scrolling passed.")
    }

    func checkSettingsAndQuit() async {
        remote.sessions = []
        // Dismissal still owns the highlight if the stream has already stopped.
        menu.players.disconnect()
        panel.cancelOperation(nil)
        precondition(!panel.isVisible && panel.contentView == nil && menu.status.isVisible)
        precondition(!menu.status.isHighlighted)
        let start = ContinuousClock.now
        button.sendAction(button.action, to: button.target)
        await waitUntil { panel.isVisible }
        precondition(start.duration(to: .now) < .milliseconds(125), "Idle Cards waited for artwork")
        precondition(panel.isVisible && panel.contentView != nil && menu.status.isVisible)
        let count = remote.commands.count
        click(x: 218, y: 126.5)
        try? await Task.sleep(for: .milliseconds(80))
        precondition(remote.commands.count == count, "Next should be disabled with no session")
        let originalFrame = anchor.frame
        let originalIcon = button.image
        inspectMenu(.settings) { menu in
            let styles = menu.item(withTitle: "Player Style")!.submenu!
            precondition(styles.item(withTitle: "Cards")?.state == .on)
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Show Menu on Click"))
        }
        click(x: 275, y: 15) // The target extends beyond the small icon.
        await waitUntil { !settings.menuFirst && menu.openMenu == nil }
        precondition(!Settings(defaults: defaults).menuFirst)
        precondition(panel.firstResponder === panel)
        precondition(button.accessibilityLabel()?.contains("Play or pause") == true)
        precondition(settings.opensControls(rightClick: false, modifiers: [.control, .shift]))
        statusClick(right: true)
        await waitUntil { !panel.isVisible }
        precondition(!panel.isVisible && panel.contentView == nil && menu.status.isVisible)
        // Model AppKit starting a highlight just as the click switches to playback.
        menu.status.update(menuFirst: false, controlsVisible: true)
        statusClick()
        await waitUntil { remote.commands.count == count + 1 }
        precondition(!menu.status.isHighlighted, "Playback left a highlight without an open menu")
        middle(anchor, point: center)
        await waitUntil { remote.commands.count >= count + 2 }
        precondition(remote.commands.dropFirst(count) == [.send(.toggle), .send(.toggle)])
        precondition(!panel.isVisible)
        statusClick(flags: .control)
        await waitUntil { panel.isVisible }
        precondition(menu.status.button === button && button.image === originalIcon)
        precondition(button.window === anchor && anchor.frame == originalFrame,
                     "Swapping the menu click moved or resized the status item")
        statusClick() // Playback shortcut while Cards is open.
        await waitUntil { remote.commands.count == count + 3 }
        precondition(remote.commands.last == .send(.toggle) && panel.isVisible && menu.status.isHighlighted)
        let starts = remote.streamStarts
        inspectMenu(.settings) { [self] gear in
            precondition(gear.item(withTitle: "Show Menu on Click")?.state == .off)
            let styles = gear.item(withTitle: "Player Style")!.submenu!
            styles.performActionForItem(at: styles.indexOfItem(withTitle: "Minimal"))
            inspectMenu(.compact, dismiss: false) { [self] minimal in
                press(compactChevron(in: minimal), releaseInside: true)
                inspectMenu(.expanded) { [self] expanded in
                    precondition(expanded.item(withTitle: "Player Style")?.isHidden == false)
                    precondition(remote.streamStarts == starts)
                }
            }
        }
        click(x: 266, y: 15)
        await waitUntil { !panel.isVisible && menu.openMenu == nil && !menu.players.isConnected }
        precondition(!panel.isVisible && menu.openMenu == nil && settings.style == .minimal)
        precondition(!shadow.isVisible && shadow.parent == nil)
        precondition(!settings.menuFirst)
        await checkMinimalKeyboard()
        await checkMinimalDismissal()
        await checkMinimalFailure()
        // A quit action can run before the Minimal popup returns. Exercise
        // teardown here so a late adapter message cannot revive a session.
        remote.sessions = [one]
        inspectMenu(.compact) { [self] minimal in
            precondition(compactChevron(in: minimal).isEnabled, "Minimal must reopen collapsed")
            precondition(menu.players.active?.state.title == one.title)
            app.delegate = nil
            menu.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            remote.receive?([one])
            precondition(menu.players.active?.state.hasPlayer == false)
        }
        statusClick(right: true)
        await waitUntil { app.delegate == nil && menu.openMenu == nil }
        precondition(!menu.status.isHighlighted)
        precondition(remote.streamStops == remote.streamStarts, "An adapter was left running")
    }

    func checkMinimalFailure() async {
        remote.autoPublish = false
        defer { remote.autoPublish = true }
        let starts = remote.streamStarts
        statusClick(right: true)
        for attempt in 1...3 {
            await waitUntil { remote.streamStarts == starts + attempt }
            remote.receive?(nil)
        }
        var checked = false
        inspectMenu(.compact) { popup in
            let notice = popup.items[1]
            precondition(!notice.isHidden && notice.title.contains(Players.retryHint))
            checked = true
        }
        await waitUntil { checked && !menu.players.isConnected }
        precondition(remote.streamStarts == starts + 3)
    }
}
