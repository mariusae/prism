import AppKit
import LightKit
import Prism

/// The app: one window on one graph, chosen once and remembered.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var graph: Graph?
    private var window: MainWindow?

    private static let graphKey = "GraphPath"
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    /// Run by a script — a snapshot, a benchmark — and not by a person: nothing is remembered, nothing watched.
    private var isScripted: Bool { environment["WEFT_LIGHT_SNAP"] != nil || environment["WEFT_LIGHT_BENCH"] != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Menus.make()
        let defaults = UserDefaults.standard
        if let path = environment["WEFT_LIGHT_GRAPH"] ?? defaults.string(forKey: Self.graphKey) {
            open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else {
            chooseGraph(nil)
        }
        if !isScripted { NSApp.activate() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        graph?.saveAll()
    }

    /// Opens the graph at a folder in the window, made one if it is none.
    private func open(_ root: URL) {
        Task {
            do {
                let account = Account.shared
                let graph = try await Graph.open(root: root, watch: !isScripted, token: account.tokenProvider, relay: Setup.relayHost)
                self.graph = graph
                if !isScripted { UserDefaults.standard.set(root.path, forKey: Self.graphKey) }
                show(graph)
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
        window?.close()
        let window = MainWindow(graph: graph, place: scriptedPlace ?? .today)
        self.window = window
        // Signed in or out: the graph opened again, as the account now is.
        window.onAccountChanged = { [weak self] in
            guard let self, let graph = self.graph else { return }
            graph.close()
            self.open(graph.root)
        }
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
            if graph == nil { NSApp.terminate(nil) }
            return
        }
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
