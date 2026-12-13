import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Swiping a card aside

/// Something a swipe does to a card.
struct SwipeAction {
    var name: String
    var symbol: String
    var tint: Color
    var run: () -> Void
}

/// What a card's swipes are, on the Mac and the phone alike.
@MainActor
extension SwipeAction {
    /// What stands for closing a card: taking it out of the river, its note
    /// kept. On the phone a way out, as an ✕ there reads as throwing away;
    /// on the Mac the ✕ a card has in its corner.
    #if os(iOS)
    static let closeSymbol = "rectangle.portrait.and.arrow.right"
    #else
    static let closeSymbol = "xmark"
    #endif

    /// Right: into the Inbox, or out of it — any card, a day's too.
    static func inbox(_ store: GraphStore, path: String, title: String) -> SwipeAction {
        let isIn = store.isInInbox(path)
        return SwipeAction(name: isIn ? "Out of Inbox" : "Inbox", symbol: isIn ? "tray.and.arrow.up" : "tray.and.arrow.down", tint: .blue) {
            withAnimation(.snappy(duration: 0.28)) { store.toggleInbox(path: path, title: title) }
        }
    }

    /// Left: closed, all the way; archived, or back, by its button. (Deleting is in the card's menu.)
    static func away(_ store: GraphStore, card: Card, draft: PageDraft, in river: River) -> [SwipeAction] {
        var actions = [SwipeAction(name: river.isFound(card.id) ? "Remove" : "Close", symbol: closeSymbol, tint: .gray) {
            withAnimation(.snappy(duration: 0.28)) { store.close(card.id, in: river) }
        }]
        if draft.exists {
            let archived = store.isArchived(card.path)
            actions.append(SwipeAction(name: archived ? "Unarchive" : "Archive", symbol: archived ? "archivebox.fill" : "archivebox", tint: .indigo) {
                withAnimation(.snappy(duration: 0.2)) { store.toggleArchived(path: card.path, title: draft.title, closing: card.id, in: river) }
            })
        }
        return actions
    }
}

/// A card swiped aside shows what the swipe would do: a little way, and
/// its actions wait to be tapped; far enough, and the outer one is done
/// on letting go. `leading` shows when swiped right, `trailing` when
/// swiped left; in each the outer action is first. A finger on the phone;
/// two on a trackpad, on the Mac, over the card.
struct CardSwipe: ViewModifier {
    var leading: [SwipeAction]
    var trailing: [SwipeAction]
    var enabled: Bool
    @State private var offset: CGFloat = 0
    /// Where it rests, open: ± the width of the actions shown.
    @State private var rest: CGFloat = 0
    @State private var committing = false
    @State private var size: CGSize = .zero
    /// How far down the card the swipe is, when that is known: its actions stand there,
    /// since a long card's middle may be out of sight.
    @State private var depth: CGFloat?

    private static let button: CGFloat = 84, gap: CGFloat = 10

    private func open(_ actions: [SwipeAction]) -> CGFloat {
        actions.isEmpty ? 0 : Self.button * CGFloat(actions.count) + Self.gap * CGFloat(actions.count + 1)
    }

    private var side: [SwipeAction] { offset > 0 ? leading : trailing }
    private var threshold: CGFloat {
        #if os(macOS)
        // A trackpad is smaller than a card is wide.
        max(open(side) + 60, min(size.width * 0.55, 300))
        #else
        max(open(side) + 40, size.width * 0.55)
        #endif
    }
    private var isShort: Bool { size.height < 80 }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .background { if offset != 0 { actions } }
            .overlay {
                // Open, a tap anywhere on the card closes it.
                // Over the card where it now is — not over the actions beside it, which are for tapping.
                if rest != 0 { Color.clear.contentShape(Rectangle()).offset(x: offset).onTapGesture { settle(to: 0) } }
            }
            #if os(macOS)
            // Where the card stands, not where it is swiped to.
            .background {
                SweepCatcher(enabled: enabled) { x, y in
                    if offset == 0 { depth = y }
                    changed(x)
                } ended: { ended($0, 0) } close: { if rest != 0 { settle(to: 0) } }
            }
            .sensoryFeedback(.alignment, trigger: committing) { _, now in now }
            #else
            .gesture(SidewaysPan(enabled: enabled, changed: changed, ended: ended))
            .sensoryFeedback(.impact(weight: .medium), trigger: committing) { _, now in now }
            #endif
            .onChange(of: enabled) { _, now in if !now { settle(to: 0) } }
    }

    private var actions: some View {
        let shown = side
        let pulled = abs(offset)
        return HStack(spacing: Self.gap) {
            // The outer action is at the screen's edge; past the threshold it takes all the room.
            ForEach(Array((offset > 0 ? shown : shown.reversed()).enumerated()), id: \.offset) { _, action in
                let isOuter = action.name == shown.first?.name
                if !committing || isOuter {
                    Button {
                        settle(to: 0)
                        action.run()
                    } label: {
                        Group {
                            if isShort {
                                // A short card: one capsule its height, the name beside the symbol.
                                HStack(spacing: 4) {
                                    Image(systemName: action.symbol).font(.system(size: 13, weight: .semibold))
                                    Text(action.name).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: committing ? .infinity : Self.button)
                                .frame(height: max(size.height, 30))
                                .background(Capsule().fill(action.tint))
                            } else {
                                // A capsule with its symbol, and under it what it does.
                                VStack(spacing: 4) {
                                    Image(systemName: action.symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                                        .frame(maxWidth: committing ? .infinity : Self.button)
                                        .frame(height: 46)
                                        .background(Capsule().fill(action.tint))
                                    Text(action.name).font(.caption.weight(.medium)).foregroundStyle(Color.inkSecondary).lineLimit(1).minimumScaleFactor(0.7)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, Self.gap)
        .frame(width: max(pulled, 0), alignment: offset > 0 ? .leading : .trailing)
        .clipped()
        .padding(.top, top ?? 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: offset > 0 ? .leading : .trailing, vertical: top == nil ? .center : .top))
        .opacity(min(pulled / 40, 1))
    }

    /// How far down the actions stand: by the pointer, within the card. Nil: at its middle.
    private var top: CGFloat? {
        guard let depth, !isShort else { return nil }
        return min(max(depth - 33, 6), max(size.height - 72, 6))
    }

    private func changed(_ x: CGFloat) {
        var to = rest + x
        // A side with nothing to do gives a little, and no more.
        if (to > 0 && leading.isEmpty) || (to < 0 && trailing.isEmpty) { to *= 0.15 }
        offset = to
        let past = abs(to) > threshold && !side.isEmpty
        if past != committing { withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { committing = past } }
    }

    private func ended(_ x: CGFloat, _ velocity: CGFloat) {
        let shown = side
        if committing, let outer = shown.first {
            settle(to: 0)
            outer.run()
            return
        }
        let width = open(shown)
        if rest != 0 {
            // Open already: swiped back, it closes.
            let back = (rest > 0) != (x > 0)
            settle(to: back && (abs(x) > 24 || abs(velocity) > 300) ? 0 : rest)
        } else if !shown.isEmpty, abs(offset) > 40 || abs(velocity) > 600 {
            settle(to: offset > 0 ? width : -width)
        } else {
            settle(to: 0)
        }
    }

    private func settle(to: CGFloat) {
        rest = to
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            offset = to
            committing = false
        }
    }
}

#if os(iOS)
/// A pan that begins only when it goes sideways: so that a river still
/// scrolls under a finger that goes down it.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var changed: (CGFloat) -> Void
    var ended: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.4
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Beside taps, not beside other pans.
            !(other is UIPanGestureRecognizer)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            // A swipe that starts on a carousel of pictures turns it: the card stays where it is.
            other is CarouselSwipe.Pan
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.enabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let x = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .changed: changed(x)
        case .ended: ended(x, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}
#endif

#if os(macOS)
/// Two fingers going across a trackpad, told from a river being scrolled:
/// which of the two a gesture is, from how it starts.
struct Sweep {
    enum Lean { case undecided, across, down }
    private(set) var lean = Lean.undecided
    private(set) var x: CGFloat = 0
    private var y: CGFloat = 0

    mutating func add(_ dx: CGFloat, _ dy: CGFloat) {
        x += dx
        y += dy
        guard lean == .undecided else { return }
        if abs(y) > 0, abs(y) >= abs(x) { lean = .down }
        else if abs(x) >= 3, abs(x) > abs(y) * 2 { lean = .across }
        else if abs(x) + abs(y) >= 8 { lean = .down }
    }
}

/// Hands two fingers swept across a card to that card, ahead of the river's
/// scrolling. Heard where every scroll of the window is (`RiverKeys`).
@MainActor
enum CardSweeps {
    fileprivate static let catchers = NSHashTable<SweepCatcher.Catcher>.weakObjects()
    /// Something stands over the river: its cards are not to be swiped.
    static var isCovered = false
    private static weak var target: SweepCatcher.Catcher?
    /// The card whose actions were last shown: closed when another is swiped, or the river scrolled.
    private static weak var last: SweepCatcher.Catcher?
    private static var sweep: Sweep?
    /// The first of a gesture, kept until it is known to be the card's: or else given back.
    private static var held: [NSEvent] = []
    private static var dropsMomentum = false

    enum Answer {
        /// The card's: to go no further.
        case taken
        /// Over a card, but the river's own scrolling.
        case scrolling
        /// Not over a card.
        case elsewhere
    }

    static func hear(_ event: NSEvent) -> Answer {
        guard event.hasPreciseScrollingDeltas, let window = event.window else { return .elsewhere }
        if event.momentumPhase != [] { return dropsMomentum ? .taken : .scrolling }
        // Where the fingers go, whichever way the system has scrolling go.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        return hear(event.phase, dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY, at: event.locationInWindow, in: window, event: event)
    }

    static func hear(_ phase: NSEvent.Phase, dx: CGFloat, dy: CGFloat, at point: NSPoint, in window: NSWindow, event: NSEvent? = nil) -> Answer {
        if phase == .began {
            dropsMomentum = false
            held = []
            // What is in a card — a carousel — ahead of the card.
            let under = isCovered ? [] : catchers.allObjects.filter { $0.isUnder(point, in: window) }
            target = under.first(where: \.isInner) ?? under.first
            sweep = target == nil ? nil : Sweep()
            if last !== target { closeLast() }
        }
        guard var now = sweep else { return .elsewhere }
        switch phase {
        case .began, .changed, .stationary:
            let before = now.lean
            now.add(dx, dy)
            sweep = now
            switch now.lean {
            case .across:
                held = []
                last = target
                target?.changed(now.x, target?.depth(of: point) ?? 0)
                return .taken
            case .undecided:
                if let event { held.append(event) }
                return .taken
            case .down:
                if before == .undecided { closeLast(); giveBack() }
                return .scrolling
            }
        case .ended, .cancelled:
            defer { sweep = nil; target = nil }
            guard now.lean == .across else { giveBack(); return .scrolling }
            dropsMomentum = true
            // Cut short, nothing is done: it goes back to where it was.
            if phase == .ended { target?.ended(now.x) } else { target?.changed(0, 0); target?.ended(0) }
            return .taken
        default:
            return .scrolling
        }
    }

    private static func closeLast() {
        last?.close()
        last = nil
    }

    /// What was kept, to the window it was for: straight there, past whoever hears first.
    private static func giveBack() {
        let events = held
        held = []
        for event in events { event.window?.sendEvent(event) }
    }
}

/// Lies behind a card, where it stands: how a sweep finds it.
struct SweepCatcher: NSViewRepresentable {
    var enabled: Bool
    /// Within a card, and swept ahead of it: a carousel.
    var isInner = false
    var changed: (CGFloat, CGFloat) -> Void
    var ended: (CGFloat) -> Void
    var close: () -> Void

    final class Catcher: NSView {
        var enabled = true
        var isInner = false
        var changed: (CGFloat, CGFloat) -> Void = { _, _ in }
        var ended: (CGFloat) -> Void = { _ in }
        var close: () -> Void = {}

        override var isFlipped: Bool { true }
        /// Never clicked.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func isUnder(_ point: NSPoint, in window: NSWindow) -> Bool {
            guard enabled, self.window === window, !isHiddenOrHasHiddenAncestor else { return false }
            // Both: what is visible of a view that does not clip can reach past it.
            let at = convert(point, from: nil)
            return bounds.contains(at) && visibleRect.contains(at)
        }

        func depth(of point: NSPoint) -> CGFloat { convert(point, from: nil).y }
    }

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        CardSweeps.catchers.add(view)
        return view
    }

    func updateNSView(_ view: Catcher, context: Context) {
        view.enabled = enabled
        view.isInner = isInner
        view.changed = changed
        view.ended = ended
        view.close = close
    }
}
#endif
