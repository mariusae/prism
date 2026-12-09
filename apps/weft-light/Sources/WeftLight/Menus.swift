import AppKit

/// The menu bar: few items, each with its key. What isn't worth a key is in the palette (⌘K).
@MainActor
enum Menus {
    static func make() -> NSMenu {
        let bar = NSMenu()
        let name = "Weft Light"

        bar.addItem(submenu(name, [
            item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        bar.addItem(submenu("File", [
            item("New Note", #selector(MainWindow.newNote(_:)), "n"),
            item("Open Notes Folder…", #selector(AppDelegate.chooseGraph(_:)), "o", [.command, .shift]),
            item("Notes on GitHub…", #selector(AppDelegate.openFromGitHub(_:))),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ]))
        bar.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        bar.addItem(submenu("View", [
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "\\"),
        ]))
        var go: [NSMenuItem] = [
            item("Today", #selector(MainWindow.goToday(_:)), "d"),
            item("Search…", #selector(MainWindow.showPalette(_:)), "k"),
            .separator(),
            item("Back", #selector(MainWindow.goBack(_:)), "["),
            item("Forward", #selector(MainWindow.goForward(_:)), "]"),
            .separator(),
        ]
        for number in 1...9 {
            let river = item("River \(number)", #selector(MainWindow.goToRiver(_:)), "\(number)")
            river.tag = number
            go.append(river)
        }
        bar.addItem(submenu("Go", go))
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.windowsMenu = window.submenu
        bar.addItem(window)
        return bar
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }
}
