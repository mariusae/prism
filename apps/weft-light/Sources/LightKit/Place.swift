import Foundation

/// Where the window is: what its river shows.
public enum Place: Hashable, Codable, Sendable {
    /// The days, today first.
    case today
    /// A saved river, by name.
    case river(String)
    /// One note, alone.
    case note(String)
    /// A note, and every note that links to it: a topic's river, made of any note.
    case linksTo(String)
}

/// Where the window has been, and where it went back from: one stack for
/// every place, each with how far down it was scrolled.
public struct History: Sendable {
    public struct Entry: Hashable, Codable, Sendable {
        public var place: Place
        public var scroll: Double
        public init(place: Place, scroll: Double = 0) {
            self.place = place
            self.scroll = scroll
        }
    }

    public private(set) var current: Entry
    public private(set) var back: [Entry] = []
    public private(set) var forward: [Entry] = []

    public init(_ place: Place) { current = Entry(place: place) }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// Goes somewhere new, leaving where it was scrolled to here. Going to
    /// where it already is goes nowhere.
    public mutating func go(to place: Place, leaving scroll: Double) {
        guard place != current.place else { return }
        current.scroll = scroll
        back.append(current)
        forward.removeAll()
        current = Entry(place: place)
    }

    public mutating func goBack(leaving scroll: Double) -> Entry? {
        guard let entry = back.popLast() else { return nil }
        current.scroll = scroll
        forward.append(current)
        current = entry
        return entry
    }

    public mutating func goForward(leaving scroll: Double) -> Entry? {
        guard let entry = forward.popLast() else { return nil }
        current.scroll = scroll
        back.append(current)
        current = entry
        return entry
    }
}
