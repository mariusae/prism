import AppKit
import Prism
import PrismKit

/// A graph open in Prism: the engine, the notes being written, and what is
/// shared by every window showing them — the type, the windows as they
/// were left. Windows show; the session writes. Everything that reads,
/// indexes, searches or syncs the graph is the engine's.
@MainActor
final class Session {
    let notebook: Notebook
    var engine: PrismEngine { notebook.engine }
    var root: URL { notebook.root }
    private(set) var windows: [PrismWindow] = []
    /// The notes open for writing, by path: one for every view of a note.
    private var drafts: [String: Draft] = [:]
    private var observer: Observer?

    var face: Typeface {
        didSet { typographyChanged() }
    }
    var size: CGFloat {
        get { CGFloat(face.settings.size) }
        set {
            var settings = face.settings
            settings.size = Double(newValue)
            face.settings = settings
            typographyChanged()
        }
    }
    var metrics: OutlineMetrics { OutlineMetrics(typography: face.typography()) }

    /// How it went, the last sync: a failure said on the pane worked in.
    private(set) var syncStatus: SyncStatus = .idle
    /// Notes changed on two devices at once, to be looked at.
    private(set) var toReview: [String] = []

    static var options: EngineOptions {
        EngineOptions(device: Host.current().localizedName ?? "Mac", authorName: nil, authorEmail: nil, exclude: [], idleSeconds: nil, indexPath: nil)
    }

    init(root: URL, token: TokenProvider? = nil) throws {
        let isRepository = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
        let engine = isRepository ? try PrismEngine.open(root: root.path, options: Self.options, token: token)
            : try PrismEngine.create(root: root.path, remoteUrl: nil, options: Self.options, token: token)
        notebook = Notebook(engine: engine, root: root)
        let defaults = UserDefaults.standard
        let ideal = Typeface.available.contains(.ideal)
        face = defaults.string(forKey: "Typeface").flatMap(Typeface.init(rawValue:)).flatMap { Typeface.available.contains($0) ? $0 : nil }
            ?? (ideal ? .ideal : .system)
        let observer = Observer(session: self)
        self.observer = observer
        engine.setObserver(observer: observer)
        engine.settle()
        if !Self.scripted { try? engine.watch() }
        refreshReview()
    }

    static var scripted: Bool { ProcessInfo.processInfo.environment["PRISM_SNAP"] != nil }

    // MARK: What the engine says

    private final class Observer: EngineObserver, @unchecked Sendable {
        weak var session: Session?
        init(session: Session) { self.session = session }
        func onEvent(event: EngineEvent) {
            Task { @MainActor [weak session] in session?.heard(event) }
        }
    }

    private func heard(_ event: EngineEvent) {
        switch event {
        case .indexUpdated(let paths), .filesChanged(let paths):
            notesChanged(Set(paths))
        case .syncStarted:
            syncStatus = .syncing
        case .syncFinished, .syncFailed:
            syncStatus = engine.status()
            windows.forEach { $0.showSync() }
            refreshReview()
        default:
            break
        }
    }

    // MARK: Notes being written

    /// The note at a path, open for writing: the one every view of it shares.
    func draft(_ path: String) -> Draft {
        if let draft = drafts[path] { return draft }
        let draft = Draft(notebook: notebook, path: path)
        drafts[path] = draft
        return draft
    }

    /// A note's file changed — written here, by a sync, by another app.
    func notesChanged(_ paths: Set<String>) {
        notebook.forget()
        for path in paths { drafts[path]?.fileChanged() }
        windows.forEach { $0.notesChanged(paths) }
        refreshReview()
    }

    func refreshReview() {
        let conflicted = ((try? engine.conflictedPages()) ?? []).map(\.path)
        guard conflicted != toReview else { return }
        toReview = conflicted
        windows.forEach { $0.showReview(conflicted) }
    }

    func syncNow() {
        save()
        engine.sync()
    }

    // MARK: Windows

    /// A new window: as one was left, or on today.
    @discardableResult
    func newWindow(_ state: PrismWindow.State? = nil) -> PrismWindow {
        let window = PrismWindow(session: self, state: state)
        windows.append(window)
        return window
    }

    func windowClosed(_ window: PrismWindow) {
        window.saveNotes()
        if windows.count == 1 { writeWindows() }
        windows.removeAll { $0 === window }
        if !windows.isEmpty { writeWindows() }
    }

    private var restored = false
    private var windowsKey: String { "Windows." + root.standardizedFileURL.path }

    /// The windows as they were left — at least one.
    func restoreWindows() {
        let saved = Self.scripted ? [] : UserDefaults.standard.string(forKey: windowsKey)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([PrismWindow.State].self, from: $0) } ?? []
        if saved.isEmpty { newWindow() } else { saved.forEach { newWindow($0) } }
        restored = true
    }

    func writeWindows() {
        guard restored, !Self.scripted, let data = try? JSONEncoder().encode(windows.map(\.state)),
              let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: windowsKey)
    }

    /// The window worked in: the key one, else the first.
    var frontWindow: PrismWindow? {
        windows.first { $0.window?.isKeyWindow == true } ?? windows.first { $0.window?.isMainWindow == true } ?? windows.first
    }

    /// Writes every note with unsaved writing, and where things were left.
    func save() {
        drafts.values.forEach { $0.saveNow() }
        windows.forEach { $0.saveNotes() }
        writeWindows()
    }

    func typographyChanged() {
        if !Self.scripted { UserDefaults.standard.set(face.rawValue, forKey: "Typeface") }
        windows.forEach { $0.typographyChanged() }
    }

    // MARK: Notes

    func entry(_ path: String) -> NoteEntry? { notebook.entry(path) }
    func notes(in lens: Lens) -> [NoteEntry] { notebook.notes(in: lens) }

    /// What a note is called in a list: a day as its date; any other by its title.
    func name(of path: String) -> (title: String, detail: String?) {
        if let day = GraphPaths.day(fromDailyPath: path) { return (DayNames.title(day), day == .today ? "Today" : nil) }
        if let week = GraphPaths.week(fromWeeklyPath: path) { return ("Week \(week.week)", DayNames.weekRange(week)) }
        return (notebook.page(path)?.label ?? (path as NSString).deletingPathExtension.components(separatedBy: "/").last ?? path, nil)
    }

    // MARK: Finding

    /// What ⌘K finds for what is typed, best first: today, a day named,
    /// the notes named so — by title or alias — then the notes that say it,
    /// each with the line saying it.
    func find(_ query: String) -> [Place] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return recentPlaces() }
        var places: [Place] = []
        if "today".hasPrefix(trimmed.lowercased()) {
            places.append(Place(title: "Today", path: GraphPaths.dailyPath(for: .today), detail: DayNames.title(.today)))
        }
        if let day = DayQuery.day(trimmed), !(day == .today && !places.isEmpty) {
            let path = GraphPaths.dailyPath(for: day)
            let relative = day == .today ? "Today" : day == Day.today.adding(-1) ? "Yesterday" : day == Day.today.adding(1) ? "Tomorrow" : "Day"
            places.append(Place(title: DayNames.title(day), path: path, detail: notebook.exists(path) ? relative : relative + " · no note yet"))
        }
        var named = Set(places.map(\.path))
        for page in notebook.complete(trimmed, limit: 20) where named.insert(page.path).inserted {
            let entry = entry(page.path)
            // Found by an alias: said so.
            let alias = entry?.aliases.first { Self.starts($0, trimmed) && !Self.starts(page.title, trimmed) }
            places.append(Place(title: name(of: page.path).title, path: page.path,
                                detail: alias.map { "as \($0)" } ?? entry.map { Self.ago.localizedString(for: $0.modified, relativeTo: Date()) },
                                flags: NoteFlags(entry, isEmptyTopic: false), cover: entry?.cover))
        }
        guard trimmed.count >= 2 else { return places }
        let typed = trimmed.split(separator: " ").map(String.init)
        for hit in notebook.search(trimmed, limit: 30) where named.insert(hit.path).inserted {
            let (snippet, marked) = Self.unmark(hit.snippet)
            let words = marked.isEmpty ? typed : marked
            // The row saying it, as old Prism showed it; else the engine's words around it.
            places.append(said(line(in: hit.path, saying: words) ?? snippet, in: hit.path, words: words))
        }
        return places
    }

    /// Nothing typed: the notes lately written in, newest first.
    private func recentPlaces() -> [Place] {
        notebook.allPages.values.filter { !$0.path.hasPrefix("templates/") && !$0.isBlank }
            .sorted { ($0.modified ?? $0.created ?? 0) > ($1.modified ?? $1.created ?? 0) }
            .prefix(20).map { page in
                let entry = entry(page.path)
                return Place(title: name(of: page.path).title, path: page.path,
                             detail: entry.map { Self.ago.localizedString(for: $0.modified, relativeTo: Date()) },
                             flags: NoteFlags(entry, isEmptyTopic: false), cover: entry?.cover)
            }
    }

    /// A line found in a note: the line itself, under its note's name — a private note's words not shown.
    private func said(_ line: String, in path: String, words: [String]) -> Place {
        let entry = entry(path)
        let name = name(of: path).title
        guard entry?.isPrivate != true, !line.isEmpty else {
            return Place(title: name, path: path, detail: entry?.isPrivate == true ? "Private" : nil,
                         flags: NoteFlags(entry, isEmptyTopic: false), cover: entry?.cover, words: words)
        }
        return Place(title: line, path: path, detail: entry.map { Self.ago.localizedString(for: $0.modified, relativeTo: Date()) },
                     flags: NoteFlags(entry, isEmptyTopic: false), trail: name, cover: entry?.cover, words: words)
    }

    /// The row of a note that says the most of the words, plain: past its frontmatter and its title.
    private func line(in path: String, saying words: [String]) -> String? {
        guard let file = notebook.read(path) else { return nil }
        var lines = file.components(separatedBy: "\n")[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        let marks = #"^\s*(#{1,6}\s+|>\s?|([-*+]|\d+[.)])\s+(\[.\]\s+)?)"#
        let wanted = words.map { $0.lowercased() }
        var best: (line: String, count: Int)?
        for line in lines where !line.hasPrefix("# ") {
            let plain = inlinePlainText(text: line.replacingOccurrences(of: marks, with: "", options: .regularExpression)).trimmingCharacters(in: .whitespaces)
            let lower = plain.lowercased()
            let count = wanted.filter { lower.contains($0) }.count
            if count > (best?.count ?? 0) { best = (plain, count) }
            if count == wanted.count { break }
        }
        return best?.line
    }

    /// The engine's snippet — matched words between `[` and `]` — as a line, and the words it matched.
    static func unmark(_ snippet: String) -> (String, [String]) {
        var line = ""
        var words: [String] = []
        var word: String?
        for character in snippet {
            switch character {
            case "[" where word == nil: word = ""
            case "]" where word != nil:
                if let found = word, !found.isEmpty, !words.contains(where: { $0.caseInsensitiveCompare(found) == .orderedSame }) { words.append(found) }
                word = nil
            default:
                line.append(character)
                word?.append(character)
            }
        }
        return (line.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces), words)
    }

    private static func starts(_ name: String, _ typed: String) -> Bool {
        let name = name.lowercased(), typed = typed.lowercased()
        return name.hasPrefix(typed) || name.contains(" " + typed)
    }

    static let ago: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    /// Sets or takes away a frontmatter key of a note — `inbox`, `pinned`, `topic`, `private`.
    func setFrontmatter(_ path: String, _ key: String, _ value: String?) {
        let draft = draft(path)
        if let value { draft.editor.setField(key: key, value: value) } else { _ = draft.editor.removeField(key: key) }
        draft.changed()
        draft.saveNow()
        draft.onReload?()
    }
}
