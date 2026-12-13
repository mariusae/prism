import Foundation
import CoreTransferable
import UniformTypeIdentifiers

/// A place in the sidebar: a river open and not saved, or one saved.
enum SidebarPlace: Hashable {
    case open(UUID)
    case saved(String)
}

extension GraphStore {
    static let firstRivers = [homeRiver, todayRiver, timelineRiver, inboxRiver, pinnedRiver]

    /// The rivers saved, other than Inbox and Pinned, in the sidebar's order.
    var otherSavedRivers: [SavedRiverInfo] { savedRivers.filter { !Self.firstRivers.contains($0.name) } }

    /// The rivers open that are not saved: made with ⌘T, or a note's, or a query's.
    var unsavedRivers: [River] {
        let saved = Set(savedRivers.map(\.name))
        return rivers.filter { $0.name.map { !saved.contains($0) } ?? true }
    }

    /// The rivers saved, as ⌘1 to ⌘9 choose them: Inbox, Pinned, then the rest in order.
    /// Not the timeline, which has a key of its own, ⌘Y: the others keep their numbers.
    var numberedRivers: [String] {
        Self.firstRivers.filter { name in name != Self.timelineRiver && savedRivers.contains { $0.name == name } } + otherSavedRivers.map(\.name)
    }

    /// Every place in the sidebar, top to bottom: what ⇧⌘[ and ⇧⌘] step through.
    var sidebarPlaces: [SidebarPlace] {
        let first = Self.firstRivers.filter { name in savedRivers.contains { $0.name == name } }
        return first.map { .saved($0) } + unsavedRivers.map { .open($0.id) } + otherSavedRivers.map { .saved($0.name) }
    }

    /// The place in the sidebar the river shown is.
    var shownPlace: SidebarPlace? {
        if let name = river.name, savedRivers.contains(where: { $0.name == name }) { return .saved(name) }
        return .open(river.id)
    }

    /// The rivers shown lately, the latest first: not the one shown now,
    /// nor Home, nor one since closed or deleted.
    var recentRivers: [SidebarPlace] {
        let saved = Set(savedRivers.map(\.name))
        return Array(shownRecently.filter { place in
            guard place != shownPlace else { return false }
            switch place {
            case .saved(let name): return name != Self.homeRiver && saved.contains(name)
            case .open(let id): return rivers.contains { $0.id == id }
            }
        }.prefix(8))
    }

    func show(_ place: SidebarPlace) {
        switch place {
        case .open(let id): if let index = rivers.firstIndex(where: { $0.id == id }) { currentRiver = index }
        case .saved(let name): openSaved(name)
        }
    }

    /// The place `by` steps along the sidebar from the one shown, round from the end to the start.
    func step(by: Int) {
        let places = sidebarPlaces
        guard !places.isEmpty else { return }
        let at = shownPlace.flatMap { places.firstIndex(of: $0) } ?? 0
        show(places[(at + by + places.count) % places.count])
    }
}

/// A saved river carried by its name, to be put elsewhere in the list.
public struct RiverName: Codable, Transferable {
    public let name: String
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .weftRiver)
    }
}

extension UTType {
    public static let weftRiver = UTType(exportedAs: "com.mariusae.weft.river")
}
