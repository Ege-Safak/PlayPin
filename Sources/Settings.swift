import AppKit
import ServiceManagement

enum PlayerStyle: String, CaseIterable {
    case minimal, cards
}

@MainActor
final class Settings: NSObject {
    private let defaults: UserDefaults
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
        menu.addItem(withTitle: "Quit PlayPin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            .target = NSApp
        return menu
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? PlayerStyle, choice != style else { return }
        defaults.set(choice.rawValue, forKey: "playerStyle")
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
