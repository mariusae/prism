import Foundation
import Prism
import PrismEmblem

/// What stands at a card's foot: the notes that speak of its note, and its tags.
struct CardFoot {
    struct Source: Hashable {
        var path: String
        var title: String
        var emblem: Emblem
    }

    var backlinks: [Source] = []
    var tags: [String] = []
}

extension GraphStore {
    private static func footKey(_ card: Card, in river: River) -> String { "\(river.id)|\(card.path)" }

    /// A card's foot as it was last seen, or nothing yet. A day of the timeline's
    /// is found out at once: come to from below, a day whose foot came after it
    /// would push down what is being read.
    func knownFoot(of card: Card, in river: River) -> CardFoot? {
        if let known = cardFeet[Self.footKey(card, in: river)] as? CardFoot { return known }
        return river.isTimeline ? foot(of: card, in: river) : nil
    }

    /// A card's foot, asked of the index.
    func foot(of card: Card, in river: River) -> CardFoot {
        func source(_ path: String) -> CardFoot.Source {
            let title = title(of: path)
            return .init(path: path, title: title, emblem: emblem(path: path, title: title))
        }
        var seen = Set<String>()
        var backlinks = ((try? engine.backlinks(path: card.path)) ?? []).compactMap { link -> CardFoot.Source? in
            guard link.source != card.path, seen.insert(link.source).inserted else { return nil }
            // The river this card is in is no news: it is where one is.
            if let here = river.name, Self.riverName(link.source) == here { return nil }
            // Pinned and the Inbox are marks of a note's own, shown as such: not pages that speak of it.
            if let held = Self.riverName(link.source), [Self.homeRiver, Self.pinnedRiver, Self.inboxRiver].contains(held) { return nil }
            return source(link.source)
        }
        // Those archived, after the rest.
        backlinks = backlinks.filter { !isArchived($0.path) } + backlinks.filter { isArchived($0.path) }
        // Today's: what links to it, and after that what was written in it — one line, "On this day".
        if card.path == "daily/\(Days.name(Date())).md" {
            backlinks += writtenToday().filter { seen.insert($0).inserted }.map(source)
        }
        let foot = CardFoot(backlinks: backlinks, tags: (try? engine.tagsOf(path: card.path)) ?? [])
        cardFeet[Self.footKey(card, in: river)] = foot
        return foot
    }
}
