import AppKit
import ServiceManagement

enum PlayerStyle: String, CaseIterable {
    case minimal, cards
}

@MainActor
final class Settings: NSObject {
    static let scrubKey = "scrubFromCurrentPosition"
    let defaults: UserDefaults
    private let loginService = SMAppService.mainApp

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.string(forKey: "playerStyle") == "classic" {
            defaults.set(PlayerStyle.minimal.rawValue, forKey: "playerStyle")
        }
    }

    var style: PlayerStyle {
        defaults.string(forKey: "playerStyle").flatMap(PlayerStyle.init(rawValue:)) ?? .minimal
    }

    var menuFirst: Bool {
        defaults.object(forKey: "menuFirst") as? Bool ?? true
    }

    var scrubFromCurrent: Bool {
        defaults.object(forKey: Self.scrubKey) as? Bool ?? true
    }

    // Targets include process IDs. Only bundle IDs survive a relaunch.
    private var totalTimeTargets = Set<String>()
    private(set) var totalTimeApps: Set<String> {
        get { Set(defaults.stringArray(forKey: "totalTimeApps") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "totalTimeApps") }
    }

    func showsTotal(for state: Playback) -> Bool {
        if let id = state.appID, !id.isEmpty { return totalTimeApps.contains(id) }
        return state.target.map(totalTimeTargets.contains) ?? false
    }

    func rememberTimeMode(_ total: Bool, for state: Playback) {
        if let id = state.appID, !id.isEmpty {
            if total { totalTimeApps.insert(id) } else { totalTimeApps.remove(id) }
        } else if let target = state.target {
            if total { totalTimeTargets.insert(target) } else { totalTimeTargets.remove(target) }
        }
    }

    func opensControls(rightClick: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        let secondary = rightClick || modifiers.contains(.control)
        return secondary != menuFirst
    }

    // Both presentations use the same actions and read the current login
    // status each time. Login consent belongs to macOS, never UserDefaults.
    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "PlayPin")
        let styles = NSMenu(title: "Player Style")
        for style in PlayerStyle.allCases {
            let item = styles.addItem(withTitle: style.rawValue.capitalized, action: #selector(selectStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style
            item.state = self.style == style ? .on : .off
        }
        menu.addItem(withTitle: styles.title, action: nil, keyEquivalent: "").submenu = styles
        if style == .cards {
            let scrub = menu.addItem(withTitle: "Drag to Scrub", action: #selector(toggleScrubbing), keyEquivalent: "")
            scrub.target = self
            scrub.state = scrubFromCurrent ? .on : .off
        }
        let mode = menu.addItem(withTitle: "Show Menu on Click", action: #selector(swapClicks), keyEquivalent: "")
        mode.target = self
        mode.state = menuFirst ? .on : .off

        let status = loginService.status
        let pending = status == .requiresApproval
        let login = menu.addItem(withTitle: pending ? "Allow in Login Items…" : "Open at Login",
                                 action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = pending ? .mixed : status == .enabled ? .on : .off
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit PlayPin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let title = NSMutableAttributedString(string: quit.title)
            title.append(NSAttributedString(string: "\u{2002}\(version)",
                                            attributes: [.foregroundColor: NSColor.tertiaryLabelColor]))
            quit.setAccessibilityLabel(quit.title)
            quit.attributedTitle = title
        }
        return menu
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? PlayerStyle, choice != style else { return }
        defaults.set(choice.rawValue, forKey: "playerStyle")
    }

    @objc private func toggleScrubbing() {
        defaults.set(!scrubFromCurrent, forKey: Self.scrubKey)
    }

    @objc private func swapClicks() {
        defaults.set(!menuFirst, forKey: "menuFirst")
    }

    @objc private func toggleLogin() {
        do {
            switch loginService.status {
            case .enabled: try loginService.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try loginService.register()
                if loginService.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
