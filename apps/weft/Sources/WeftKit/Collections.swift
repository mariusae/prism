import Prism
import SwiftUI

/// How notes are sorted out, in three kinds, each its own question:
///
/// - **Tags** say what a note is, or is about: `#person`, `#link`.
/// - **Rivers** are what is being done with notes: working sets, held by
///   hand or found by a query. *Pinned* and *Inbox* are two such: saved
///   rivers, `rivers/Pinned.md` and `rivers/Inbox.md` — a note pinned is a
///   card of the one, a page shared to read a card of the other.
/// - **States** are where a note is in its life, and change how it is
///   treated everywhere: `task: todo | done`, `returns:` (away from a
///   river till a day), and `archived: true` — kept as it is, out of the
///   way: dimmed, found after the rest, left out of queries unless they ask.
extension GraphStore {
    /// The river that is always there, first: where Weft opens, and where
    /// the house button goes. A saved river like any other, in its file.
    public static let homeRiver = "Home"
    /// The river of every note changed today: a query, kept so.
    public static let todayRiver = "Today"
    static let todayQuery = "modified: today\nsort: -modified"
    /// The saved river a note is pinned by being in.
    public static let pinnedRiver = "Pinned"
    /// The saved river of what is waiting to be read.
    public static let inboxRiver = "Inbox"

    // MARK: Home

    /// Home, made if there is none yet: a river with a house, and nothing in it.
    func ensureHome() {
        let file = root.appendingPathComponent("rivers/\(Self.homeRiver).md")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        _ = try? engine.saveRiver(name: Self.homeRiver, river: SavedRiver(cards: [], query: nil, placed: [], folded: [], pinned: [], opened: [], hidden: [], icon: "house", color: nil, place: nil))
        refreshSavedRivers()
    }

    /// Today, made a river of what was changed today if it is not one — its
    /// icon, colour and place kept; what was held in it, as it now finds
    /// its own. On a new day, the cards closed in it yesterday come back.
    func ensureToday(now: Date = Date()) {
        let saved = (try? engine.river(name: Self.todayRiver)) ?? nil
        let day = Days.name(now)
        let key = "WeftTodayRiverDay:\(root.path)"
        let newDay = UserDefaults.standard.string(forKey: key) != day
        if let saved, saved.query == Self.todayQuery, saved.cards.isEmpty, !newDay || saved.hidden.isEmpty {
            UserDefaults.standard.set(day, forKey: key)
            return
        }
        var today = saved ?? SavedRiver(cards: [], query: nil, placed: [], folded: [], pinned: [], opened: [], hidden: [], icon: "sun.max", color: nil, place: nil)
        today.query = Self.todayQuery
        today.cards = []
        if newDay { today.hidden = [] }
        _ = try? engine.saveRiver(name: Self.todayRiver, river: today)
        UserDefaults.standard.set(day, forKey: key)
        refreshSavedRivers()
    }

    /// Home, shown — made first, if it never was.
    public func goHome() {
        ensureHome()
        openSaved(Self.homeRiver)
        // Not read into the index yet, as when Weft has only just opened: Home, as its file says.
        if river.name != Self.homeRiver {
            let home = River()
            home.name = Self.homeRiver
            home.icon = "house"
            rivers.append(home)
            currentRiver = rivers.count - 1
        }
    }

    // MARK: Pinned and Inbox

    /// Whether a note is a card of a saved river — of the tab that has it
    /// open, if one does, as it is now.
    public func isIn(_ river: String, path: String) -> Bool {
        _ = indexRevision
        if let open = rivers.first(where: { $0.name == river }) { return open.cards.contains { $0.path == path && $0.focus == nil } }
        // Read from its file once — asked for every card as its menu is made — until it changes.
        if let known = knownMembers[river] { return known.contains(path) }
        let members = Set(members(of: river))
        knownMembers[river] = members
        return members.contains(path)
    }

    public func isPinned(_ path: String) -> Bool { isIn(Self.pinnedRiver, path: path) }
    public func isInInbox(_ path: String) -> Bool { isIn(Self.inboxRiver, path: path) }

    /// The notes a saved river holds, as paths, in its order.
    func members(of river: String) -> [String] {
        let saved = (try? engine.river(name: river)) ?? nil
        return saved?.cards.filter { $0.focus == nil }.map { path(named: $0.title) } ?? []
    }

    /// A note put into a saved river — at its head, or its foot — or taken
    /// out of it: the tab that has it open, or its file. Made if there is
    /// none yet.
    public func setIn(_ river: String, path: String, title: String, _ isIn: Bool, atEnd: Bool = false) {
        guard self.isIn(river, path: path) != isIn else { return }
        if let open = rivers.first(where: { $0.name == river }) {
            if isIn {
                let card = Card(path: path, title: title)
                if atEnd { open.cards.append(card) } else { open.cards.insert(card, at: 0) }
            } else {
                open.cards.removeAll { $0.path == path && $0.focus == nil }
            }
            save(open)
            rememberRivers()
        } else {
            var saved = ((try? engine.river(name: river)) ?? nil)
                ?? SavedRiver(cards: [], query: nil, placed: [], folded: [], pinned: [], opened: [], hidden: [], icon: nil, color: nil, place: nil)
            let name = linkName(path: path, title: title)
            if isIn {
                let card = RiverCard(title: name, focus: nil, foldedRows: [], placeRank: nil, placeKey: nil)
                if atEnd { saved.cards.append(card) } else { saved.cards.insert(card, at: 0) }
            } else {
                saved.cards.removeAll { $0.focus == nil && self.path(named: $0.title) == path }
            }
            _ = try? engine.saveRiver(name: river, river: saved)
            noteSaved(river)
            if !savedRivers.contains(where: { $0.name == river }) { refreshSavedRivers() }
        }
        touchCollections()
    }

    public func togglePinned(path: String, title: String) {
        let now = !isPinned(path)
        setIn(Self.pinnedRiver, path: path, title: title, now, atEnd: true)
        undoable(now ? "Pinned" : "Unpinned", symbol: now ? "pin" : "pin.slash") { [weak self] in self?.setIn(Self.pinnedRiver, path: path, title: title, !now, atEnd: true) }
    }

    public func toggleInbox(path: String, title: String) {
        let now = !isInInbox(path)
        setIn(Self.inboxRiver, path: path, title: title, now)
        undoable(now ? "Added to Inbox" : "Out of Inbox", symbol: now ? "tray.and.arrow.down" : "tray.and.arrow.up") { [weak self] in self?.setIn(Self.inboxRiver, path: path, title: title, !now) }
    }

    /// Moves the index's revision on, for what reads a river's membership.
    func touchCollections() {
        knownMembers.removeAll()
        collectionsRevision += 1
    }

    // MARK: Archived

    /// Whether a note is archived: kept as it is, out of the way.
    public func isArchived(_ path: String) -> Bool {
        _ = collectionsRevision
        return archived.contains(path)
    }

    /// Archives a note, or brings it back; for a moment, undone as easily.
    /// Archives a note, or brings it back. Archived from its card in a river,
    /// the card is closed there too: put away is out of the way. Undo brings
    /// the note back, and its card.
    public func toggleArchived(path: String, title: String, closing card: Card.ID? = nil, in river: River? = nil) {
        let draft = draft(path: path, title: title)
        let now = !draft.isMarked("archived")
        draft.setField("archived", values: now ? ["true"] : [])
        draft.saveNow()
        if now { archived.insert(path) } else { archived.remove(path) }
        // The card it was archived from, closed — and where it stood, to come back to.
        var closed: (river: River, after: Card.ID?)?
        // Kept as a card closed is, to be opened again (⇧⌘T) once the offer to undo is gone.
        var action: Int?
        if now, let card, let river, let place = river.all.firstIndex(where: { $0.id == card }), let shown = river.card(card) {
            closed = (river, place > 0 ? river.all[place - 1].id : nil)
            action = remember(shut: [(shown, river.cards.firstIndex { $0.id == card } ?? 0, river.isFound(card))], in: river, archived: true)
            river.close(card)
            rememberRivers()
        }
        touchCollections()
        undoable(now ? "Archived" : "Unarchived", symbol: "archivebox", said: now ? "Archived “\(draft.title)”" : "Unarchived “\(draft.title)”") { [weak self] in
            guard let self else { return }
            if let action { self.forgetShut(action: action) }
            let draft = self.draft(path: path, title: title)
            draft.setField("archived", values: now ? [] : ["true"])
            draft.saveNow()
            if now { self.archived.remove(path) } else { self.archived.insert(path) }
            if let closed { self.show(path: path, title: title, after: closed.after, in: closed.river) }
            self.touchCollections()
        }
    }
}

/// "Archived", small, beside an archived note's title.
struct ArchivedLabel: View {
    var body: some View {
        Label("Archived", systemImage: "archivebox")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.inkSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.inkText.opacity(0.07)))
            .fixedSize()
    }
}
