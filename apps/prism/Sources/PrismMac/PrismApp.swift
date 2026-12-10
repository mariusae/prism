import AppKit
import Prism
import PrismKit

/// Prism: the daily notes, a note at a time, gathered by a few lenses. A
/// view on the Prism engine, which reads, indexes and syncs the graph.
@MainActor
final class PrismApp: NSObject, NSApplicationDelegate {
    private var session: Session?

    /// View ▸ Appearance: light, dark, or as the system is.
    @objc func chooseAppearance(_ sender: NSMenuItem) {
        guard let appearance = (sender.representedObject as? String).flatMap(Appearance.init(rawValue:)) else { return }
        Appearance.current = appearance
    }

    /// View ▸ Typeface.
    @objc func chooseTypeface(_ sender: NSMenuItem) {
        guard let face = Typeface(rawValue: sender.representedObject as? String ?? "") else { return }
        session?.face = face
    }

    @objc func biggerText(_ sender: Any?) { session.map { $0.size = min(26, $0.size + 1) } }
    @objc func smallerText(_ sender: Any?) { session.map { $0.size = max(11, $0.size - 1) } }
    @objc func actualSizeText(_ sender: Any?) { session.map { $0.size = CGFloat($0.face.defaults.size) } }

    /// File ▸ New Window (⇧⌘N): another window on the graph, on today.
    @objc func newWindow(_ sender: Any?) {
        guard let session else { return }
        session.newWindow().showWindow(nil)
        session.writeWindows()
    }

    /// Prism ▸ Settings: the typography window.
    @objc func showSettings(_ sender: Any?) {}

    func applicationDidFinishLaunching(_ notification: Notification) {
        Typeface.registerBundled()
        NSApp.mainMenu = Self.menu()
        Appearance.current.apply()
        let environment = ProcessInfo.processInfo.environment
        // A script's graph, as it says; else the graph last opened.
        let path = environment["PRISM_GRAPH"] ?? UserDefaults.standard.string(forKey: "GraphPath")
        guard let path else { return openFolder() }
        start(URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
        guard let session else { return }
        if environment["PRISM_SNAP"] != nil { return runScript(session, environment) }
        session.restoreWindows()
        session.windows.forEach { $0.showWindow(nil) }
        NSApp.activate()
    }

    private func start(_ root: URL) {
        do {
            session = try Session(root: root)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// No graph yet: a folder chosen to keep one in.
    private func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder your notes are kept in"
        guard panel.runModal() == .OK, let url = panel.url else { return NSApp.terminate(nil) }
        UserDefaults.standard.set(url.path, forKey: "GraphPath")
        start(url)
        session?.restoreWindows()
        session?.windows.forEach { $0.showWindow(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { session?.save() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let session {
            session.newWindow().showWindow(nil)
        }
        return true
    }

    /// A scripted run, as old Prism's: `PRISM_GRAPH` the graph, `PRISM_SNAP`
    /// the picture drawn of the window; `PRISM_LENS` a lens, `PRISM_LIST=0`
    /// the list put away, `PRISM_NOTE` a note open, `PRISM_BESIDE` one
    /// beside it, `PRISM_SEARCH` words searched, `PRISM_FACE` and
    /// `PRISM_SIZE` the type, `PRISM_DARK=1` the dark, `PRISM_WIDTH` and
    /// `PRISM_HEIGHT` the window's size, `PRISM_WAIT` seconds to wait first.
    private func runScript(_ session: Session, _ environment: [String: String]) {
        if environment["PRISM_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if environment["PRISM_DARK"] == "0" { NSApp.appearance = NSAppearance(named: .aqua) }
        if let face = environment["PRISM_FACE"].flatMap(Typeface.init(rawValue:)) { session.face = face }
        if let size = environment["PRISM_SIZE"].flatMap(Double.init) { session.size = CGFloat(size) }
        session.restoreWindows()
        guard let window = session.windows.first else { exit(1) }
        window.window?.setFrame(NSRect(x: -4000, y: 0, width: Double(environment["PRISM_WIDTH"] ?? "") ?? 1180,
                                       height: Double(environment["PRISM_HEIGHT"] ?? "") ?? 780), display: false)
        // Never on screen: drawn where it is, unordered — the system would tile a window put off screen.
        window.window?.contentView?.layoutSubtreeIfNeeded()
        if let lens = environment["PRISM_LENS"].flatMap(Lens.init(rawValue:)) { window.chooseForScript(lens) }
        if let query = environment["PRISM_FIND"] { window.commandBarForScript(query) }
        if environment["PRISM_LIST"] == "0" { window.toggleList(nil) }
        if let note = environment["PRISM_NOTE"] { window.open(note) }
        if let note = environment["PRISM_BESIDE"] { window.open(note, beside: true) }
        if let query = environment["PRISM_SEARCH"] { window.searchForScript(query) }
        let wait = environment["PRISM_WAIT"].flatMap(Double.init) ?? 1.2
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if environment["PRISM_DEBUG"] != nil { FileHandle.standardError.write("frame \(window.window!.frame) screen \(String(describing: window.window!.screen?.frame))\n".data(using: .utf8)!) }
            window.snapshot(to: URL(fileURLWithPath: environment["PRISM_SNAP"]!)) { exit(0) }
        }
    }

    private static func menu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        submenu("Prism", [
            item("About Prism", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(PrismApp.showSettings(_:)), ","),
            .separator(),
            item("Hide Prism", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Prism", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("New Window", #selector(PrismApp.newWindow(_:)), "n", [.command, .shift]),
            .separator(),
            item("Close", #selector(PrismWindow.closePaneOrWindow(_:)), "w"),
        ])
        let findInNote = item("Find in Note…", #selector(PrismWindow.findInNote(_:)), "f", [.command, .shift])
        findInNote.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            findInNote,
        ])
        let appearances = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appearances.submenu = NSMenu(title: "Appearance")
        for appearance in Appearance.allCases {
            let choice = item(appearance.title, #selector(PrismApp.chooseAppearance(_:)))
            choice.representedObject = appearance.rawValue
            appearances.submenu?.addItem(choice)
        }
        let faces = NSMenuItem(title: "Typeface", action: nil, keyEquivalent: "")
        faces.submenu = NSMenu(title: "Typeface")
        for face in Typeface.available {
            let choice = item(face.title, #selector(PrismApp.chooseTypeface(_:)))
            choice.representedObject = face.rawValue
            faces.submenu?.addItem(choice)
        }
        var lenses: [NSMenuItem] = Lens.listed.enumerated().map { i, lens in
            let choice = item(lens.title, #selector(PrismWindow.showLens(_:)), lens.key)
            choice.tag = i
            choice.image = NSImage(systemSymbolName: lens.symbol, accessibilityDescription: nil)
            return choice
        }
        lenses += [
            item("Show List", #selector(PrismWindow.toggleList(_:)), "l", [.command, .option]),
            .separator(),
            appearances,
            faces,
            item("Bigger", #selector(PrismApp.biggerText(_:)), "+"),
            item("Smaller", #selector(PrismApp.smallerText(_:)), "-"),
            item("Actual Size", #selector(PrismApp.actualSizeText(_:))),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
        submenu("View", lenses)
        submenu("Go", [
            item("Go to…", #selector(PrismWindow.showCommandBar(_:)), "k"),
            {
                // ⌘O, as it always was: the same.
                let alternate = item("Go to…", #selector(PrismWindow.showCommandBar(_:)), "o")
                alternate.isHidden = true
                alternate.allowsKeyEquivalentWhenHidden = true
                return alternate
            }(),
            .separator(),
            item("Back", #selector(PrismWindow.goBack(_:)), "["),
            item("Forward", #selector(PrismWindow.goForward(_:)), "]"),
            .separator(),
            item("Today", #selector(PrismWindow.goToday(_:)), "d"),
            item("Previous Day", #selector(PrismWindow.previousDay(_:)), "[", [.command, .option]),
            item("Next Day", #selector(PrismWindow.nextDay(_:)), "]", [.command, .option]),
        ])
        submenu("Note", [
            item("Add to Inbox", #selector(PrismWindow.toggleInbox(_:)), "i", [.command, .shift]),
            item("Pin", #selector(PrismWindow.togglePinned(_:)), "p", [.command, .shift]),
            item("Relate To…", #selector(PrismWindow.relateNote(_:)), "l", [.command, .control]),
            {
                let topic = item("Topic", #selector(PrismWindow.toggleTopic(_:)))
                topic.subtitle = "Marked #, and offered first when linking"
                topic.toolTip = "A topic gathers what links to it: marked # wherever it is listed, and offered first when you type [[ or @."
                return topic
            }(),
            {
                let secret = item("Private", #selector(PrismWindow.togglePrivate(_:)))
                secret.subtitle = "Its words kept out of lists, its links not looked up"
                secret.toolTip = "A private note keeps to itself: its words are not shown in lists or in sync messages, and its links are never looked up."
                return secret
            }(),
            .separator(),
            .separator(),
            item("Copy Link", #selector(PrismWindow.copyNoteLink(_:))),
            item("Show in Finder", #selector(PrismWindow.revealNoteInFinder(_:))),
            .separator(),
        ])
        submenu("Graph", [
            item("Sync Now", #selector(PrismWindow.syncNow(_:)), "r"),
        ])
        let window = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        window.submenu = NSMenu(title: "Window")
        window.submenu?.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.submenu?.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        main.addItem(window)
        NSApp.windowsMenu = window.submenu
        // Help, for macOS's own search of every menu: how a command is found.
        let help = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        help.submenu = NSMenu(title: "Help")
        main.addItem(help)
        NSApp.helpMenu = help.submenu
        let order = ["Prism", "File", "Edit", "Format", "View", "Outline", "Note", "Go", "Graph", "Window", "Help"]
        let items = main.items
        main.removeAllItems()
        for item in items.sorted(by: { (order.firstIndex(of: $0.submenu?.title ?? $0.title) ?? order.count) < (order.firstIndex(of: $1.submenu?.title ?? $1.title) ?? order.count) }) {
            main.addItem(item)
        }
        return main
    }
}

extension PrismApp: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(chooseAppearance(_:)) {
            item.state = item.representedObject as? String == Appearance.current.rawValue ? .on : .off
        }
        if item.action == #selector(chooseTypeface(_:)) {
            item.state = item.representedObject as? String == session?.face.rawValue ? .on : .off
        }
        return true
    }
}
