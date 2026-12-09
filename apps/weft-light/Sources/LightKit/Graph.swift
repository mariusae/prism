import Foundation
import Prism

/// A graph open in Weft Light: the engine, and the notes being written in
/// it. Opened off the main thread, and indexed after the window is up: what
/// is asked before then is answered from the index as it was left.
@MainActor
public final class Graph {
    public let engine: PrismEngine
    public let root: URL
    /// The notes open for writing, by path: one for every card showing a note.
    private var drafts: [String: Draft] = [:]
    private var observer: Observer?

    /// Pages the index changed, by path: told to whatever shows them.
    public var onPagesChanged: ((Set<String>) -> Void)?
    /// The engine's sync, as it goes.
    public var onSync: ((SyncStatus) -> Void)?
    /// Whether the index has caught up with the files since the graph opened.
    public private(set) var isSettled = false

    nonisolated public static var options: EngineOptions {
        EngineOptions(device: Host.current().localizedName ?? "Mac", authorName: nil, authorEmail: nil, exclude: [], idleSeconds: nil, indexPath: nil)
    }

    /// Opens the graph at a folder — made a graph if it is none yet — off the main thread.
    /// With a `token` it backs up as that GitHub account; with a `relay`
    /// too, it hears there of each push from another device, and syncs then.
    public static func open(root: URL, watch: Bool = true, token: TokenProvider? = nil, relay: String? = nil) async throws -> Graph {
        let engine = try await Task.detached(priority: .userInitiated) { () throws -> PrismEngine in
            let isRepository = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
            return isRepository
                ? try PrismEngine.open(root: root.path, options: Graph.options, token: token)
                : try PrismEngine.create(root: root.path, remoteUrl: nil, options: Graph.options, token: token)
        }.value
        let graph = Graph(engine: engine, root: root)
        graph.start(watch: watch)
        if watch, token != nil, engine.remoteUrl() != nil {
            if let relay { try? engine.listen(relay: relay) }
            graph.poll(listening: relay != nil)
        }
        return graph
    }

    private var polling: Task<Void, Never>?

    /// Syncs now and then: seldom while the relay says when to.
    private func poll(listening: Bool) {
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(listening ? 300 : 60))
                guard let self, !Task.isCancelled else { return }
                if case .syncing = self.engine.status() { continue }
                self.syncNow()
            }
        }
    }

    /// Saves what is being written, and backs it up.
    public func syncNow() {
        saveAll()
        let engine = engine
        Task.detached(priority: .utility) { engine.sync() }
    }

    /// Lets go of the graph: before it is opened again, as another account.
    public func close() {
        polling?.cancel()
        saveAll()
        engine.stopListening()
    }

    private init(engine: PrismEngine, root: URL) {
        self.engine = engine
        self.root = root
    }

    /// Listens to the engine, and lets it catch up — off the main thread.
    private func start(watch: Bool) {
        let observer = Observer(graph: self)
        self.observer = observer
        engine.setObserver(observer: observer)
        let engine = engine
        Task.detached(priority: .utility) {
            engine.settle()
            if watch { try? engine.watch() }
            await MainActor.run { [weak self] in self?.settled() }
        }
    }

    /// Waits until the index has caught up: for what is measured, or scripted.
    public func settle() async {
        let engine = engine
        await Task.detached { engine.settle() }.value
    }

    private func settled() {
        isSettled = true
        onPagesChanged?([])
    }

    private final class Observer: EngineObserver, @unchecked Sendable {
        weak var graph: Graph?
        init(graph: Graph) { self.graph = graph }
        func onEvent(event: EngineEvent) {
            Task { @MainActor [weak graph] in graph?.heard(event) }
        }
    }

    private func heard(_ event: EngineEvent) {
        switch event {
        case .filesChanged(let paths):
            for path in paths { drafts[path]?.fileChanged() }
        case .indexUpdated(let paths):
            onPagesChanged?(Set(paths))
        case .syncStarted, .syncFinished, .syncFailed:
            onSync?(engine.status())
        default:
            break
        }
    }

    // MARK: Notes

    /// The note at a path, open for writing: the same one for every card that shows it.
    public func draft(_ path: String) -> Draft {
        if let draft = drafts[path] { return draft }
        let draft = Draft(graph: self, path: path)
        drafts[path] = draft
        return draft
    }

    /// Lets go of a note no card shows any more: saved first.
    public func release(_ path: String) {
        drafts.removeValue(forKey: path)?.saveNow()
    }

    /// Saves every note being written.
    public func saveAll() {
        for draft in drafts.values { draft.saveNow() }
    }

    public func read(_ path: String) -> String? { (try? engine.read(path: path)) ?? nil }
    public func page(_ path: String) -> PageInfo? { (try? engine.page(path: path)) ?? nil }
    public func resolve(_ name: String) -> ResolvedPage? { (try? engine.resolve(name: name)) ?? nil }

    /// What a page is shown as called.
    public func label(of path: String) -> String {
        if let date = Days.date(of: path) { return Days.title(of: date) }
        return page(path)?.label ?? (path as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")
    }

    // MARK: Rivers

    /// The days in time's order, as Reflect's stream has them: those written
    /// before today above it, today whether or not it is written yet, and
    /// those written ahead of it below.
    public func days() -> [String] {
        let today = Days.today
        let written = ((try? engine.allPages()) ?? []).lazy.filter { $0.kind == "day" && $0.path != today }.map(\.path).sorted()
        return written.filter { $0 < today } + [today] + written.filter { $0 > today }
    }

    /// The saved rivers, as the sidebar lists them.
    public func shelf() -> [RiverEntry] { (try? engine.riverShelf()) ?? [] }

    /// The pages a saved river shows: held, then found; gone ones left out.
    public func pages(ofRiver name: String) -> [String] {
        guard let river = (try? engine.riverPages(name: name)) ?? nil else { return [] }
        var seen = Set<String>()
        return (river.held.compactMap(\.page) + river.found).map(\.path).filter { seen.insert($0).inserted }
    }

    /// What links to a page, a card's foot.
    public func linkedFrom(_ path: String) -> [LinkedFrom] { (try? engine.linkedFrom(path: path)) ?? [] }

    // MARK: Finding

    /// Pages by name, for a palette: those whose title begins as typed, then those that say it.
    public func find(_ typed: String, limit: Int = 20) -> [PageInfo] {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return recent(limit: limit) }
        var found = (try? engine.complete(typed: trimmed, limit: UInt32(limit))) ?? []
        var seen = Set(found.map(\.path))
        for hit in (try? engine.search(typed: trimmed, limit: UInt32(limit))) ?? [] where seen.insert(hit.path).inserted {
            if let page = page(hit.path) { found.append(page) }
            if found.count >= limit { break }
        }
        return found
    }

    /// The pages changed last.
    public func recent(limit: Int = 12) -> [PageInfo] {
        let pages = (try? engine.allPages()) ?? []
        return Array(pages.sorted { ($0.modified ?? 0) > ($1.modified ?? 0) }.prefix(limit))
    }

    /// Makes a note of a title, and says where it is.
    public func newNote(title: String) -> String? {
        try? engine.createNote(title: title)
    }
}
