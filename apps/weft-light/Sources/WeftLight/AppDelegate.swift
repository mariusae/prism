import AppKit
import LightKit
import Prism

/// The app: one window on one graph, chosen once and remembered.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var graph: Graph?
    private var window: MainWindow?
    private var github: GitHubWindow?
    /// A graph on its way open: the app has something to stay for.
    private var isOpening = false

    private static let graphKey = "GraphPath"
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    /// Run by a script — a snapshot, a benchmark — and not by a person: nothing is remembered, nothing watched.
    private var isScripted: Bool { environment["WEFT_LIGHT_SNAP"] != nil || environment["WEFT_LIGHT_BENCH"] != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Menus.make()
        NSApp.mainMenu?.item(withTitle: "Go")?.submenu?.delegate = self
        let defaults = UserDefaults.standard
        if let path = environment["WEFT_LIGHT_GRAPH"] ?? defaults.string(forKey: Self.graphKey) {
            open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else if Account.shared.isAvailable {
            openFromGitHub(nil)
        } else {
            chooseGraph(nil)
        }
        if !isScripted { NSApp.activate() }
    }

    /// The Go menu, about to open: its rivers named.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if let window { window.nameRiverItems(in: menu) } else { menu.items.filter { $0.action == #selector(MainWindow.goToRiver(_:)) }.forEach { $0.isHidden = true } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { graph != nil }

    /// Come back to: what another device wrote, brought in.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let graph, !isScripted, Account.shared.isSignedIn, graph.engine.remoteUrl() != nil else { return }
        if case .syncing = graph.engine.status() { return }
        graph.syncNow()
    }

    func applicationWillResignActive(_ notification: Notification) { graph?.saveAll() }

    /// Notes on GitHub: sign in, open a repository's graph, or put this folder up.
    @objc func openFromGitHub(_ sender: Any?) {
        github?.close()
        let unconnected = graph.flatMap { $0.engine.remoteUrl() == nil ? $0.root : nil }
        let window = GitHubWindow(asks: .init(
            open: { [weak self] folder in self?.open(folder) },
            useFolder: { [weak self] in self?.chooseGraph(nil) },
            unconnected: unconnected,
            connect: { [weak self] repository in try await self?.connect(to: repository) },
            signedInOrOut: { [weak self] in self?.reopen() }))
        github = window
        // Closed with nothing open, and nothing being chosen: nothing to stay for.
        window.onClose = { [weak self] in
            Task { @MainActor in
                guard let self, self.graph == nil, !self.isOpening, NSApp.modalWindow == nil else { return }
                NSApp.terminate(nil)
            }
        }
        window.showWindow(nil)
    }

    /// The graph open now, given the repository as its remote, opened again, and synced up.
    private func connect(to repository: GitHubRepository) async throws {
        guard let graph else { return }
        graph.close()
        try await GitHubGraphs.connect(graph.root, to: repository.cloneUrl)
        open(graph.root, thenSync: true)
    }

    /// The graph opened again, as the account now is.
    private func reopen() {
        guard let graph else { return }
        graph.close()
        open(graph.root)
    }

    func applicationWillTerminate(_ notification: Notification) {
        graph?.saveAll()
    }

    /// Opens the graph at a folder in the window, made one if it is none.
    private func open(_ root: URL, thenSync: Bool = false) {
        isOpening = true
        Task {
            defer { isOpening = false }
            do {
                let account = Account.shared
                let graph = try await Graph.open(root: root, watch: !isScripted, token: account.tokenProvider, relay: Setup.relayHost)
                self.graph = graph
                if !isScripted { UserDefaults.standard.set(root.path, forKey: Self.graphKey) }
                show(graph)
                if thenSync { graph.syncNow() }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open “\(root.lastPathComponent)”"
                alert.informativeText = String(describing: error)
                alert.runModal()
                chooseGraph(nil)
            }
        }
    }

    private func show(_ graph: Graph) {
        // The window before is closed only once this one is up: closing the last would quit.
        let before = self.window
        let window = MainWindow(graph: graph, place: scriptedPlace ?? .today)
        self.window = window
        defer { before?.close() }
        // Signed in or out: the graph opened again, as the account now is.
        window.onAccountChanged = { [weak self] in self?.reopen() }
        window.onGitHub = { [weak self] in self?.openFromGitHub(nil) }
        if isScripted {
            Task { await runScript(window, graph: graph) }
        } else {
            window.showWindow(nil)
        }
    }

    @objc func chooseGraph(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = "Choose the folder your notes are in, or a new one."
        guard panel.runModal() == .OK, let url = panel.url else {
            if graph == nil, github?.window?.isVisible != true { NSApp.terminate(nil) }
            return
        }
        graph?.close()
        open(url)
    }

    // MARK: Scripts: snapshots and benchmarks

    private var scriptedPlace: Place? {
        guard let place = environment["WEFT_LIGHT_PLACE"] else { return nil }
        if place == "today" { return .today }
        if place.hasPrefix("river:") { return .river(String(place.dropFirst(6))) }
        if place.hasPrefix("note:") { return .note(String(place.dropFirst(5))) }
        return nil
    }

    private func runScript(_ window: MainWindow, graph: Graph) async {
        let size = (environment["WEFT_LIGHT_SIZE"] ?? "1180x780").split(separator: "x").compactMap { Double($0) }
        if size.count == 2 { window.window?.setContentSize(NSSize(width: size[0], height: size[1])) }
        if environment["WEFT_LIGHT_BENCH"] != nil {
            await Bench.run(window, graph: graph)
            NSApp.terminate(nil)
            return
        }
        await graph.settle()
        window.reload()
        if let typed = environment["WEFT_LIGHT_PALETTE"] { window.showPalette(typed: typed) }
        try? await Task.sleep(for: .milliseconds(Int((Double(environment["WEFT_LIGHT_WAIT"] ?? "1") ?? 1) * 1000)))
        if let path = environment["WEFT_LIGHT_SNAP"] { Snapshot.take(window, to: URL(fileURLWithPath: path)) }
        NSApp.terminate(nil)
    }
}
