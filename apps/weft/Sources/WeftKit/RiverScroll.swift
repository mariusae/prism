import SwiftUI

/// Keeps where a river was read to, and takes it back there: the card at
/// the top of what shows, and how far into it. Each card says where it
/// stands as the river is scrolled; the one across the top is the place.
/// Shown again, the river is scrolled to that card, then down by as much.
@MainActor
final class RiverScroll {
    /// Where each card's top stands, in the scroll view's own space.
    private var tops: [Card.ID: CGFloat] = [:]
    /// Not taken down until the place is gone back to: the river is laid
    /// out at its top first, which is not where it was read to.
    private(set) var restoring = true
    /// How far the river is scrolled, as the scroll view says — counted
    /// from above the bar's room, which a scroll to a place is not.
    var offset: CGFloat = 0
    var inset: CGFloat = 0

    /// A card's frame as the river is scrolled: the place, if it is the one across the top.
    func saw(_ card: Card, at frame: CGRect, in river: River, top: CGFloat = 0) {
        tops[card.id] = frame.minY
        guard !restoring else { return }
        if frame.minY <= top + 0.5, frame.maxY > top {
            let place = River.ScrollPlace(spot: card.spot, offset: Double(top - frame.minY))
            if river.scrolled != place { river.scrolled = place }
        } else if !river.isTimeline, river.all.first?.id == card.id, frame.minY > top {
            // Above the first card: the river's very top.
            if river.scrolled != nil { river.scrolled = nil }
        }
    }

    /// Counts the times a card was gone to, so that only the last of them goes on being seen to.
    private var landings = 0
    /// Whether a card is being gone to: what passes the top on the way, laid out
    /// at guessed heights, is not what is read.
    private(set) var isLanding = false

    /// Goes to a card however far off it is, its top to stand at `top`. The cards
    /// between here and there have only a guess at their heights until they are
    /// drawn, so a jump over many comes down somewhere near: it is looked at
    /// again, and put right, until the card stands where it should.
    func land(on id: Card.ID, in river: River? = nil, proxy: ScrollViewProxy, position: Binding<ScrollPosition>, top: CGFloat, near: Bool, done: @escaping () -> Void = {}) {
        landings += 1
        let landing = landings
        isLanding = true
        if near { withAnimation(.snappy(duration: 0.24)) { proxy.scrollTo(id, anchor: .top) } } else { proxy.scrollTo(id, anchor: .top) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(near ? 280 : 40))
            var still = 0
            for _ in 0..<16 {
                guard let self, self.landings == landing else { return done() }
                if let stands = self.tops[id], abs(stands - top) <= 1 {
                    // Where it should be, twice over: nothing above it is moving any more.
                    still += 1
                    if still == 1 { self.isLanding = false; river?.landed(on: id); done() }
                    if still > 2 { return }
                } else if let stands = self.tops[id] {
                    still = 0
                    let to = max(self.offset + self.inset + (stands - top), 0)
                    // At the river's very top, or its end, it can stand no higher.
                    position.wrappedValue.scrollTo(y: to)
                } else {
                    proxy.scrollTo(id, anchor: .top)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
            if self?.landings == landing { self?.isLanding = false }
            river?.landed(on: id)
            done()
        }
    }

    /// Scrolled by hand: where it was going no longer matters.
    func letGo() {
        landings += 1
        isLanding = false
    }

    /// The timeline, shown: on today, or where it was being read.
    func openDays(_ river: River, proxy: ScrollViewProxy, position: Binding<ScrollPosition>, top: CGFloat, done: @escaping () -> Void) {
        guard let place = river.placeRead else {
            restoring = false
            return done()
        }
        restoring = true
        land(on: place.card, in: river, proxy: proxy, position: position, top: top - place.into, near: false) { [weak self] in
            self?.restoring = false
            done()
        }
    }

    /// Back to where the river was read to: the card brought to the top,
    /// then the river moved down by how far into it the place was.
    func restore(_ river: River, proxy: ScrollViewProxy, position: Binding<ScrollPosition>, top: CGFloat = 0) {
        guard let place = river.scrolled, let card = river.card(spot: place.spot) else {
            restoring = false
            return
        }
        restoring = true
        proxy.scrollTo(card.id, anchor: .top)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            if let stands = self.tops[card.id] {
                position.wrappedValue.scrollTo(y: max(self.offset + self.inset + (stands - top) + CGFloat(place.offset), 0))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.restoring = false }
        }
    }
}
