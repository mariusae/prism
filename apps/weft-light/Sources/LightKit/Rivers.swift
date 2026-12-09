import Foundation
import Prism

/// A saved river changed by hand: a card held or let go, folded or opened.
/// Each change is read from the file, made, and written back — the engine
/// keeps what the file has that a river does not read.
public extension Graph {
    private func river(_ name: String) -> SavedRiver? { (try? engine.river(name: name)) ?? nil }

    private func save(_ river: SavedRiver, as name: String) {
        _ = try? engine.saveRiver(name: name, river: river)
    }

    /// What a link to a page says: the name a river's card is kept by.
    private func cardName(of path: String) -> String {
        page(path)?.title ?? (path as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")
    }

    private func path(ofCard card: RiverCard) -> String? { resolve(card.title)?.path }

    /// A new river, with nothing in it.
    func makeRiver(_ name: String) {
        guard river(name) == nil else { return }
        save(SavedRiver(cards: [], query: nil, placed: [], folded: [], pinned: [], opened: [], hidden: [], icon: nil, color: nil, place: nil), as: name)
    }

    /// Sets the rivers in this order on the shelf: each given its place,
    /// 1, 2, 3…; only those whose place changes are written.
    func order(rivers names: [String]) {
        for (index, name) in names.enumerated() {
            guard var river = river(name) else { continue }
            let place = Double(index + 1)
            if river.place == place { continue }
            river.place = place
            save(river, as: name)
        }
    }

    /// Whether a page is held in a river by hand: what can be let go of.
    func holds(_ name: String, _ path: String) -> Bool {
        river(name)?.cards.contains { self.path(ofCard: $0) == path } ?? false
    }

    /// Holds a page in a river, at its end; one held there already stays where it is.
    func add(_ path: String, toRiver name: String) {
        guard var river = river(name), !holds(name, path) else { return }
        river.cards.append(RiverCard(title: cardName(of: path), focus: nil, foldedRows: [], placeRank: nil, placeKey: nil))
        // Found by its query and hidden from it: shown again, now that it is held.
        river.hidden.removeAll { $0 == cardName(of: path) }
        save(river, as: name)
    }

    /// Puts a page among a river's held cards before another (`nil`: after
    /// the last held). One its query found is held from then on, where it was put.
    func move(_ path: String, inRiver name: String, before target: String?) {
        guard path != target, var river = river(name) else { return }
        let title = cardName(of: path)
        let card = river.cards.first { self.path(ofCard: $0) == path } ?? RiverCard(title: title, focus: nil, foldedRows: [], placeRank: nil, placeKey: nil)
        river.cards.removeAll { self.path(ofCard: $0) == path }
        river.hidden.removeAll { $0 == title }
        let index = target.flatMap { target in river.cards.firstIndex { self.path(ofCard: $0) == target } } ?? river.cards.count
        river.cards.insert(card, at: index)
        save(river, as: name)
    }

    /// Lets go of a page in a river: one held is taken out; one its query found is hidden.
    func remove(_ path: String, fromRiver name: String) {
        guard var river = river(name) else { return }
        let before = river.cards.count
        river.cards.removeAll { self.path(ofCard: $0) == path }
        if river.cards.count == before { river.hidden.append(cardName(of: path)) }
        save(river, as: name)
    }

    /// The pages a river shows folded: their titles only.
    func folded(inRiver name: String) -> Set<String> {
        Set((river(name)?.folded ?? []).compactMap { resolve($0)?.path })
    }

    func setFolded(_ folded: Bool, _ path: String, inRiver name: String) {
        guard var river = river(name) else { return }
        let title = cardName(of: path)
        river.folded.removeAll { $0 == title }
        if folded { river.folded.append(title) }
        save(river, as: name)
    }

    /// Whether a note has a field set true: `archived`, `private`.
    func isMarked(_ path: String, _ key: String) -> Bool {
        draft(path).editor.field(key: key) == "true"
    }

    /// Sets a field true, or takes it away.
    func mark(_ path: String, _ key: String, _ on: Bool) {
        let draft = draft(path)
        if on { draft.editor.setField(key: key, value: "true") } else { _ = draft.editor.removeField(key: key) }
        draft.changed()
        draft.saveNow()
    }
}
