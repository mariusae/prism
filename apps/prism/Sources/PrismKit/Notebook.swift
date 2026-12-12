import Foundation
import Prism

/// What Prism knows of a note to list it, name it and flag it: its page as
/// the engine indexes it, and what its frontmatter says. Asked of the
/// engine, never kept: the engine's index is the one there is.
public struct NoteEntry: Hashable, Sendable {
    public var path: String
    public var title: String
    public var aliases: [String] = []
    public var day: Day?
    public var modified: Date
    public var isPrivate = false
    /// Its place among the pinned, by number; nil, not pinned.
    public var pin: Int?
    public var isTopic = false
    public var isInInbox = false
    public var isTemplate = false
    public var cover: String?
    public var icon: String?
    /// The notes its frontmatter `related:` names.
    public var related: [String] = []
    public var isUntitled = false
    /// What a link to it is written with.
    public var linkText: String

    public init(path: String, title: String, modified: Date) {
        self.path = path
        self.title = title
        linkText = title
        self.modified = modified
        day = GraphPaths.day(fromDailyPath: path)
    }
}

extension PageInfo {
    /// What a link to the page is written with: its title — but a day's or
    /// a week's date as its file has it, and the file's name for a note
    /// never given a title, whose first words change.
    public var linkText: String { isUntitled || kind != "note" ? name : title }
}

/// A frontmatter flag as Prism writes it, and how it reads one: `true`,
/// `yes`, `1` — or, for `pinned`, a number.
enum Flag {
    static func isSet(_ values: [String]?) -> Bool {
        guard let value = values?.first?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return !["", "false", "no", "0"].contains(value)
    }
}

/// The graph as Prism sees it: the engine, asked. Nothing here is a copy
/// of what the engine holds, but for what is asked again and again while
/// one thing is drawn — dropped whenever the engine says its index moved.
@MainActor
public final class Notebook {
    public let engine: PrismEngine
    public let root: URL
    private var entries: [String: NoteEntry] = [:]
    private var pages: [String: PageInfo]?

    public init(engine: PrismEngine, root: URL) {
        self.engine = engine
        self.root = root
    }

    /// The index moved: what was asked of it, asked again.
    public func forget() {
        entries.removeAll(keepingCapacity: true)
        pages = nil
    }

    // MARK: Files

    public func read(_ path: String) -> String? { (try? engine.read(path: path)) ?? nil }

    @discardableResult
    public func write(_ path: String, _ content: String) -> Bool { (try? engine.write(path: path, content: content)) ?? false }

    public func exists(_ path: String) -> Bool { page(path) != nil || FileManager.default.fileExists(atPath: url(for: path).path) }

    public func url(for path: String) -> URL { root.appendingPathComponent(path) }

    // MARK: Pages

    public var allPages: [String: PageInfo] {
        if let pages { return pages }
        let all = Dictionary(((try? engine.allPages()) ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        pages = all
        return all
    }

    public func page(_ path: String) -> PageInfo? { allPages[path] }

    /// A note's entry: its page and its frontmatter's say.
    public func entry(_ path: String) -> NoteEntry? {
        if let entry = entries[path] { return entry }
        guard let page = page(path) else { return nil }
        var entry = NoteEntry(path: path, title: page.title, modified: Date(timeIntervalSince1970: TimeInterval(page.modified ?? page.created ?? 0)))
        entry.isPrivate = page.isPrivate
        entry.isUntitled = page.isUntitled
        entry.linkText = page.linkText
        let fields = Dictionary(((try? engine.fields(path: path)) ?? []).map { ($0.key.lowercased(), $0.values) }, uniquingKeysWith: { a, _ in a })
        entry.aliases = fields["aliases"] ?? []
        entry.isInInbox = Flag.isSet(fields["inbox"])
        entry.isTopic = Flag.isSet(fields["topic"])
        entry.isTemplate = Flag.isSet(fields["template"])
        if Flag.isSet(fields["pinned"]) { entry.pin = Int(fields["pinned"]?.first ?? "") ?? Int.max }
        entry.cover = fields["cover"]?.first
        entry.icon = fields["icon"]?.first
        entry.related = fields["related"] ?? []
        entries[path] = entry
        return entry
    }

    /// The notes a lens lists that are pages' flags: the inbox, the pinned.
    public func notes(in lens: Lens) -> [NoteEntry] {
        guard let query = lens.query, let found = try? engine.runQuery(body: query, this: nil) else { return [] }
        return found.pages.compactMap { entry($0.path) }
    }

    /// The days with a note, by day.
    public var days: [Day: String] {
        var days: [Day: String] = [:]
        for path in allPages.keys {
            if let day = GraphPaths.day(fromDailyPath: path) { days[day] = path }
        }
        return days
    }

    /// The number the next note pinned is given: after every other.
    public var nextPinOrder: Int {
        ((try? engine.fieldValues(key: "pinned")) ?? [:]).values.compactMap { Int($0) }.max().map { $0 + 1 } ?? 1
    }

    /// A note's title, as the engine settles it.
    public func title(_ path: String) -> String { page(path)?.title ?? (path as NSString).lastPathComponent }

    /// A note by name — date, title, alias — as a link resolves it.
    public func resolve(_ name: String) -> ResolvedPage? { (try? engine.resolve(name: name)) ?? nil }

    public func backlinks(to path: String) -> [PageLink] { (try? engine.backlinks(path: path)) ?? [] }

    public func openTasks() -> [TaskInfo] { (try? engine.openTasks()) ?? [] }

    public func search(_ words: String, limit: Int = 40) -> [SearchHit] { (try? engine.search(typed: words, limit: UInt32(limit))) ?? [] }

    public func complete(_ typed: String, limit: Int = 20) -> [PageInfo] { (try? engine.complete(typed: typed, limit: UInt32(limit))) ?? [] }
}
