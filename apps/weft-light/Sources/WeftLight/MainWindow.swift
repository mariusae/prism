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

        show(history.current)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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
        let shelf = graph.shelf()
        guard sender.tag >= 1, sender.tag <= shelf.count else { return }
        go(to: .river(shelf[sender.tag - 1].name))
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
            let engine = graph.engine
            Task.detached { _ = try? engine.syncNow(full: false) }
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
        default: true
        }
    }

    func windowWillClose(_ notification: Notification) {
        graph.saveAll()
    }

    // MARK: Measured

    var riverController: RiverController { river }
}
