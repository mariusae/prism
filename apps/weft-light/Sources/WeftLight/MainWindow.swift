import AppKit
import LightKit
import Prism
import PrismEditor

/// The one window: rivers in a sidebar, the river shown beside them, and
/// one history of where it has been. No tabs, no toolbar: the text is the chrome.
@MainActor
final class MainWindow: NSWindowController, NSWindowDelegate {
    let graph: Graph
    private(set) var history: History
    private let split = NSSplitViewController()
    private let sidebar: Sidebar
    private let river: RiverController
    private var palette: Palette?

    init(graph: Graph, place: Place) {
        self.graph = graph
        history = History(place)
        sidebar = Sidebar(graph: graph)
        river = RiverController(graph: graph)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Weft Light"
        window.minSize = NSSize(width: 520, height: 360)
        window.setFrameAutosaveName("Main")
        super.init(window: window)
        window.delegate = self

        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 320
        side.canCollapse = true
        split.addSplitViewItem(side)
        let content = NSSplitViewItem(viewController: river)
        content.minimumThickness = 360
        split.addSplitViewItem(content)
        window.contentViewController = split
        if window.frame.width < 600 { window.setContentSize(NSSize(width: 1180, height: 780)) }
        window.center()

        sidebar.onGo = { [weak self] place in self?.go(to: place) }
        sidebar.onBack = { [weak self] in self?.goBack(nil) }
        sidebar.onForward = { [weak self] in self?.goForward(nil) }
        sidebar.onSearch = { [weak self] in self?.showPalette(nil) }
        river.onOpen = { [weak self] path in self?.go(to: .note(path)) }
        river.onGo = { [weak self] place in self?.go(to: place) }
        river.onNewRiver = { [weak self] path in self?.showPalette(typed: "", mode: .newRiver(with: path)) }
        river.onFollow = { [weak self] link in self?.follow(link) }
        graph.onPagesChanged = { [weak self] paths in self?.pagesChanged(paths) }
        graph.onSync = { [weak self] status in self?.sidebar.showSync(status) }
        sidebar.onSyncClicked = { [weak self] view in self?.showBackupMenu(at: view) }
        sidebar.showSync(graph.engine.status())

        show(history.current)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Asked of the app when the account changes: the graph opened again, as it.
    var onAccountChanged: (() -> Void)?
    /// Asked to show notes on GitHub.
    var onGitHub: (() -> Void)?

    /// Backup's menu, under its line in the sidebar: who is signed in, back up now, sign in or out.
    private func showBackupMenu(at view: NSView) {
        let menu = NSMenu()
        let account = Account.shared
        if !account.isAvailable {
            menu.addItem(withTitle: "This build can’t sign in to GitHub", action: nil, keyEquivalent: "")
        } else if account.isSignedIn {
            menu.addItem(withTitle: "Signed in to GitHub" + (account.login.map { " as \($0)" } ?? ""), action: nil, keyEquivalent: "")
            if graph.engine.remoteUrl() == nil {
                menu.addItem(MenuAction(title: "Back Up to GitHub…") { [weak self] in self?.onGitHub?() })
            } else {
                menu.addItem(MenuAction(title: "Back Up Now") { [weak self] in self?.graph.syncNow() })
            }
            menu.addItem(MenuAction(title: "Open Notes from GitHub…") { [weak self] in self?.onGitHub?() })
            menu.addItem(.separator())
            menu.addItem(MenuAction(title: "Sign Out") { [weak self] in
                account.signOut()
                self?.onAccountChanged?()
            })
        } else {
            menu.addItem(MenuAction(title: "Sign In to GitHub…") { [weak self] in
                account.signIn { failure in
                    if let failure {
                        let alert = NSAlert()
                        alert.messageText = "Not signed in"
                        alert.informativeText = failure
                        alert.runModal()
                    } else {
                        self?.onAccountChanged?()
                    }
                }
            })
        }
        menu.items.forEach { if $0.action == nil, $0.submenu == nil, !$0.isSeparatorItem { $0.isEnabled = false } }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Going places

    func go(to place: Place) {
        history.go(to: place, leaving: river.scroll)
        show(history.current)
    }

    private func show(_ entry: History.Entry) {
        river.show(entry.place, scroll: entry.scroll)
        sidebar.select(entry.place)
        sidebar.canGoBack = history.canGoBack
        sidebar.canGoForward = history.canGoForward
        if entry.place == .today, entry.scroll == 0 { river.focusFirst() }
    }

    /// The river shown again from what the graph says now.
    func reload() {
        river.reload()
        sidebar.reload()
    }

    private func pagesChanged(_ paths: Set<String>) {
        river.pagesChanged(paths)
        sidebar.reload()
    }

    private func follow(_ link: EditorLink) {
        switch link {
        case .page(let name):
            if let path = graph.resolve(name)?.path { go(to: .note(path)) }
        case .web(let address):
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        case .tag(let tag):
            showPalette(typed: "#" + tag)
        }
    }

    @objc func goToday(_ sender: Any?) {
        if history.current.place == .today {
            river.scrollToTop()
            river.focusFirst()
        } else {
            go(to: .today)
        }
    }

    @objc func goBack(_ sender: Any?) {
        guard let entry = history.goBack(leaving: river.scroll) else { return }
        show(entry)
    }

    @objc func goForward(_ sender: Any?) {
        guard let entry = history.goForward(leaving: river.scroll) else { return }
        show(entry)
    }

    @objc func goToRiver(_ sender: NSMenuItem) {
        let names = sidebar.riverNames
        guard sender.tag >= 1, sender.tag <= names.count else { return }
        go(to: .river(names[sender.tag - 1]))
    }

    @objc func newNote(_ sender: Any?) {
        showPalette(typed: "", mode: .newNote)
    }

    @objc func showPalette(_ sender: Any?) {
        showPalette(typed: "")
    }

    func showPalette(typed: String, mode: Palette.Mode = .find) {
        guard let window else { return }
        palette?.close()
        let palette = Palette(graph: graph, over: window, mode: mode)
        palette.onChoose = { [weak self] choice in self?.chose(choice) }
        self.palette = palette
        palette.show(typed: typed)
    }

    private func chose(_ choice: Palette.Choice) {
        switch choice {
        case .page(let path): go(to: .note(path))
        case .river(let name): go(to: .river(name))
        case .today: goToday(nil)
        case .create(let title):
            if let path = graph.newNote(title: title) {
                go(to: .note(path))
                river.focusFirst()
            }
        case .add(let path):
            if !river.add(path) { go(to: .note(path)) }
        case .makeRiver(let name, let page):
            graph.makeRiver(name)
            if let page { graph.add(page, toRiver: name) }
            sidebar.reload()
            go(to: .river(name))
        case .newRiver:
            showPalette(typed: "", mode: .newRiver(with: nil))
        case .toggleSidebar: split.toggleSidebar(nil)
        case .syncNow:
            graph.syncNow()
        case .reveal:
            if case .note(let path) = history.current.place {
                NSWorkspace.shared.activateFileViewerSelecting([graph.root.appendingPathComponent(path)])
            }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): history.canGoBack
        case #selector(goForward(_:)): history.canGoForward
        case #selector(goToRiver(_:)):
            item.tag >= 1 && item.tag <= sidebar.riverNames.count
        default: true
        }
    }

    /// The Go menu's rivers named as the sidebar lists them, the one shown
    /// ticked; those past the last river not shown.
    func nameRiverItems(in menu: NSMenu) {
        let names = sidebar.riverNames
        for item in menu.items where item.action == #selector(goToRiver(_:)) {
            let has = item.tag >= 1 && item.tag <= names.count
            item.title = has ? names[item.tag - 1] : "River \(item.tag)"
            item.isHidden = !has
            if has, case .river(let shown) = history.current.place { item.state = shown == names[item.tag - 1] ? .on : .off } else { item.state = .off }
        }
    }

    func windowWillClose(_ notification: Notification) {
        graph.saveAll()
    }

    // MARK: Measured

    var riverController: RiverController { river }
}
