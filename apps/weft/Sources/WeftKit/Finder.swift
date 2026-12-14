import SwiftUI
import Prism
import PrismEmblem

/// What ⌘K finds, on the Mac and on the phone. With nothing typed: today,
/// what is pinned and in the Inbox, what was written last. Typed: the cards
/// and rivers of that name, the pages, a new page so named, the rows of this
/// river, then the pages and the PDFs saying it; `#tag` the pages of a tag;
/// `is:task` what is to do.
@MainActor
struct Finder {
    let store: GraphStore

    struct Row: Identifiable {
        var id: String
        var symbol: String
        var name: String
        var detail: String = ""
        var snippet: String?
        /// The page it is of: shown beside the list while it is chosen.
        var path: String?
        /// For a page: what stands for it, in place of the symbol.
        var emblem: Emblem?
        /// For a to-do: ticks it off.
        var tick: (@MainActor (GraphStore) -> Void)?
        var open: @MainActor (GraphStore) -> Void
        /// With ⌘: to the note where it already is, in an open river.
        var goTo: (@MainActor (GraphStore) -> Void)?
    }

    struct Section: Identifiable {
        var id: String
        var title: String?
        var rows: [Row]
    }

    // What its keys are, said on the Mac alone: a phone has none.
    #if os(macOS)
    private static let returns = "↩", goes = "  ⌘↩"
    #else
    private static let returns = "", goes = ""
    #endif

    func sections(for typed: String) -> [Section] {
        let name = typed.trimmingCharacters(in: .whitespaces)
        var found: [Section] = []
        if name.hasPrefix("#") {
            return tagged(String(name.dropFirst()))
        }
        if name.lowercased().replacingOccurrences(of: " ", with: "") == "is:task" {
            return tasks()
        }
        if name.isEmpty {
            let today = Days.name(Date())
            let todayRow = Row(id: "today", symbol: "calendar", name: "Today", detail: today, path: "daily/\(today).md") { $0.open(name: today, after: $0.river.selected) }
            found.append(Section(id: "today", title: nil, rows: [todayRow]))
            let pinned = query("in: Pinned")
            let inbox = query("in: Inbox")
            if !pinned.isEmpty { found.append(Section(id: "pinned", title: "Pinned", rows: pinned.map { page($0) })) }
            if !inbox.isEmpty { found.append(Section(id: "inbox", title: "Inbox", rows: inbox.map { page($0, detail: "Inbox") })) }
            let held = Set(pinned.map(\.path) + inbox.map(\.path))
            found.append(Section(id: "recent", title: "Recent", rows: query("sort: -modified\nlimit: 30").filter { !held.contains($0.path) }.map { page($0) }))
        } else {
            var top: [Row] = []
            // A day or a week asked for in words: today, last tuesday, next week, Jan 3.
            if let when = store.spoken(name) {
                top.append(Row(id: "day:\(when.name)", symbol: "calendar", name: when.said, detail: when.name) { $0.open(name: when.name, after: $0.river.selected) })
            }
            // The river's own notes come first: what is open is what is most often meant.
            let here = store.river.all.filter { Self.names(store.title(of: $0.path, or: $0.title), name) }.prefix(4)
            top += here.map { card($0) }
            // Rivers called so: the tab that has one, or a saved one opened in a tab of its own.
            top += rivers(named: name)
            let open = Set(here.map(\.path))
            let completed = ((try? store.engine.complete(typed: name, limit: 8)) ?? []).filter { !open.contains($0.path) }
            let pages = completed
            // Notes of one title are told apart by their files' names.
            let shared = store.sharedTitles(among: pages)
            top += pages.map { found in
                page(found, detail: shared.contains(found.title) ? linkName(path: found.path).map { "\($0) · \(when(found))" } : nil)
            }
            let key = nameKey(name: name)
            if !pages.contains(where: { nameKey(name: $0.title) == key || nameKey(name: $0.name) == key }), !here.contains(where: { nameKey(name: store.title(of: $0.path, or: $0.title)) == key }), store.resolve(name)?.exists != true {
                top.append(Row(id: "new", symbol: "plus", name: "New note “\(name)”", detail: Self.returns) { _ = $0.newPage(title: name) })
            }
            found.append(Section(id: "names", title: nil, rows: top))
            // Rows of the river's cards that say it — what Go to Row was.
            let rows = RiverOutline.lines(RiverOutline.read(store.river, in: store), typed: name).filter { $0.isFound && $0.row != nil }.prefix(6)
            if !rows.isEmpty {
                found.append(Section(id: "rows", title: "In This River", rows: rows.map { line in
                    let card = store.river.card(line.card)
                    return Row(id: "row:\(line.id)", symbol: line.done == true ? "checkmark.square" : line.done == false ? "square" : "list.bullet.indent", name: line.words,
                               detail: card.map { store.title(of: $0.path, or: $0.title) } ?? "", path: card?.path) { store in
                        store.goToRow(card: line.card, index: line.row ?? 0)
                    }
                }))
            }
            // The pages saying it, after the pages named it.
            let named = Set(pages.map(\.path)).union(open)
            let hits = ((try? store.engine.search(typed: name, limit: 12)) ?? []).filter { !named.contains($0.path) && !Papers.isPaper($0.asset ?? "") }
            if !hits.isEmpty {
                found.append(Section(id: "text", title: "In Text", rows: hits.map { hit in
                    Row(id: "text:\(hit.path)", symbol: "text.magnifyingglass", name: hit.title, snippet: hit.snippet.replacingOccurrences(of: "\n", with: " "), path: hit.path) { store in
                        // Found by what it says: shown narrowed to where it says it, the words marked.
                        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                        let river = store.river
                        river.open(Card(path: hit.path, title: hit.title, lens: .words(words)), after: river.selected)
                        store.rememberRivers()
                    }
                }))
            }
        }
        if !name.isEmpty {
            // And the PDFs saying it: each opened where it does.
            let papers = (try? store.engine.searchPapers(typed: name, limit: 6)) ?? []
            if !papers.isEmpty {
                found.append(Section(id: "papers", title: "In PDFs", rows: papers.map { hit in
                    let file = ((hit.asset ?? "") as NSString).lastPathComponent
                    return Row(id: "paper:\(hit.asset ?? hit.path)", symbol: "doc.richtext", name: hit.title, detail: file, snippet: hit.snippet, path: hit.path) { $0.look(atPaper: hit, finding: name) }
                }))
            }
        }
        return found
    }

    // MARK: Pages, cards and rivers

    func page(_ page: PageInfo, detail: String? = nil, snippet: String? = nil) -> Row {
        // In a river — open already, else its home — said so; and ⌘ goes there.
        let place = store.openPlace(of: page.path)
        let river = place.map { store.title(of: store.rivers[$0.river]) } ?? store.home(of: page.path)
        let shown = river.map { "In \($0)\(Self.goes)" }
        var row = Row(id: "page:\(page.path)\(snippet == nil ? "" : ":text")", symbol: symbol(forKind: page.kind), name: page.title, detail: shown ?? detail ?? when(page), snippet: snippet, path: page.path, emblem: snippet == nil ? store.emblem(page) : nil) {
            $0.open(page: page, after: $0.river.selected)
        }
        if river != nil { row.goTo = { $0.goToNote(path: page.path, title: page.title) } }
        return row
    }

    private func when(_ page: PageInfo) -> String {
        guard let modified = page.modified else { return "" }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .abbreviated
        return relative.localizedString(for: Date(timeIntervalSince1970: TimeInterval(modified)), relativeTo: Date())
    }

    private func query(_ body: String) -> [PageInfo] {
        (try? store.engine.runQuery(body: body, this: nil).pages) ?? []
    }

    /// A card of the river shown, to go to where it stands.
    private func card(_ card: Card, snippet: String? = nil) -> Row {
        let label = store.title(of: card.path, or: card.title)
        return Row(id: "card:\(card.id)\(snippet == nil ? "" : ":text")", symbol: "doc.text", name: label, detail: snippet == nil ? "In this river" : "", snippet: snippet, path: card.path, emblem: snippet == nil ? store.emblem(path: card.path, title: card.title) : nil) { store in
            store.leaving()
            withAnimation(.snappy(duration: 0.24)) { store.river.reveal(card.id) }
        }
    }

    /// The rivers called what was typed: those open first — gone to in
    /// their tabs — then the saved ones that are not, opened in new tabs.
    private func rivers(named name: String) -> [Row] {
        var rows: [Row] = []
        var shown = Set<String>()
        for (index, river) in store.rivers.enumerated() where index != store.currentRiver {
            let title = store.title(of: river)
            guard Self.names(title, name) else { continue }
            if let saved = river.name { shown.insert(saved) }
            rows.append(Row(id: "river:\(river.id)", symbol: "square.stack", name: title, detail: "Open River",
                            emblem: Emblem(title: title, icon: river.icon, color: river.color)) { store in
                guard let index = store.rivers.firstIndex(where: { $0.id == river.id }) else { return }
                store.currentRiver = index
            })
        }
        if let current = store.river.name { shown.insert(current) }
        for saved in store.savedRivers where !shown.contains(saved.name) && Self.names(saved.name, name) {
            rows.append(Row(id: "saved:\(saved.name)", symbol: "square.stack", name: saved.name,
                            detail: saved.isQuery ? "Query River" : "River · \(saved.cards) \(saved.cards == 1 ? "card" : "cards")", emblem: saved.emblem) { store in
                store.openSaved(saved.name)
            })
        }
        return Array(rows.prefix(4))
    }

    /// Whether every word typed begins a word of a name.
    static func names(_ label: String, _ typed: String) -> Bool {
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }
        return typed.lowercased().split { !$0.isLetter && !$0.isNumber }.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
    }

    // MARK: Tags and tasks

    /// `#tag`: the pages of the tag typed whole; while it is being typed, the tags it begins.
    private func tagged(_ typed: String) -> [Section] {
        let tags = (try? store.engine.tags()) ?? []
        let typed = typed.lowercased()
        var found: [Section] = []
        if let tag = tags.first(where: { $0.tag.lowercased() == typed }) {
            found.append(Section(id: "tagged", title: "#\(tag.tag)", rows: query("tag: \(tag.tag)\nsort: -modified").map { page($0) }))
        }
        let others = tags.filter { $0.tag.lowercased().hasPrefix(typed) && $0.tag.lowercased() != typed }
        if !others.isEmpty {
            found.append(Section(id: "tags", title: "Tags", rows: others.prefix(30).map { tag in
                Row(id: "tag:\(tag.tag)", symbol: "number", name: tag.tag, detail: "\(tag.pages)") { $0.open(name: tag.tag, after: $0.river.selected) }
            }))
        }
        return found
    }

    /// `is:task`: what is to do — the open boxes in notes.
    private func tasks() -> [Section] {
        var found: [Section] = []
        let tasks = (try? store.engine.openTasks()) ?? []
        let rows = tasks.prefix(60).enumerated().map { index, task in
            Row(id: "task:\(index)", symbol: "square", name: inlinePlainText(text: task.text), detail: Self.pageName(task.path), path: task.path, tick: { store in
                _ = try? store.engine.setTask(path: task.path, row: task.row, text: task.text, done: true)
            }) { store in
                let title = store.title(of: task.path)
                store.show(path: task.path, title: title, after: store.river.selected)
                store.rememberRivers()
            }
        }
        if !rows.isEmpty { found.append(Section(id: "tasks", title: "Tasks", rows: rows)) }
        return found
    }

    static func pageName(_ path: String) -> String {
        String(path.split(separator: "/").last ?? "").replacingOccurrences(of: ".md", with: "")
    }
}
