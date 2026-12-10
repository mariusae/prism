#if os(iOS)
import Prism
import PrismEmblem
import SwiftUI
import UIKit

/// What the shell is showing over the river, if anything.
@MainActor
@Observable
final class PhoneState {
    enum Start: Identifiable {
        /// To look around: the rivers, what was written last.
        case browse
        /// To find a note or name a new one, the keyboard up at once.
        case add
        /// To look around, the keyboard up at once: finding, from the river's name.
        case find
        var id: Int {
            switch self {
            case .browse: 0
            case .add: 1
            case .find: 2
            }
        }
    }

    var start: Start?
    var showsOverview = false
    /// Whether the river shown is seen whole: its cards as tiles.
    var showsCards = false
    var showsSettings = false
    /// The bar drawn small, while the river is read down.
    var tucked = false
    var keyboardUp = false
    /// How far the river has been dragged aside, on its way to the next.
    var swipe: CGFloat = 0
    /// The river being named.
    var naming: River?
    var name = ""
    /// The card held and carried, over whichever river.
    let carry = CardCarry()
    /// + held, or a widget or a control asking: what is said, into a new note.
    /// The shell's, not a bar's: there may be no bar up when it is asked for.
    let held = HeldDictation()
    /// Listening because a widget or a control asked: a tap of + ends it, not a lifting.
    var listensUntilTapped = false
    /// The river turning under a card carried to the screen's edge.
    @ObservationIgnored var edgeTurn: Task<Void, Never>?
}

/// Weft on the phone: one river at a time, the next a swipe of the bar
/// away, and everything else reached from the one glass bar at the foot.
struct PhoneShell: View {
    let store: GraphStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = PhoneState()
    /// Whether the window is wide enough for two panes: an iPhone Duo
    /// opened, an iPad. A note's pages are then read beside the river,
    /// not over it.
    @State private var isWide = false
    /// Whether the page read beside the river fills the window for now.
    @State private var readerFull = false
    /// The page read beside the river, kept as it fills the window and goes back.
    @State private var readerWeb = ReaderKeeper()

    /// How wide a window is, at least, to be read beside.
    static let twoPanes: CGFloat = 600

    var body: some View {
        Group {
            if isWide, let reading = store.river.reading {
                let web = readerWeb.web(for: reading.path)
                let panel = ReaderPanel(store: store, river: store.river, place: reading, shared: web, expanded: $readerFull).id(reading.path)
                // Filling the window, it is laid over both: the river stays as it was, under it.
                SidePanes {
                    shell
                } secondary: {
                    if readerFull { Color.inkCard } else { panel }
                }
                .overlay { if readerFull { panel.transition(.opacity) } }
            } else {
                shell
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.twoPanes } action: { isWide = $0 }
        .animation(.snappy(duration: 0.3), value: store.river.reading?.path)
        .onChange(of: store.river.reading == nil) { _, closed in if closed { readerFull = false } }
        // The river shown: first among those offered when the app's icon is held.
        .onChange(of: store.river.name, initial: true) { RiverShortcuts.looked(at: store.river, in: store) }
    }

    /// Whether the right edge's room is the status bar's — wider than the
    /// foot's, and wide enough to stand buttons in.
    static func barOnSide(_ insets: EdgeInsets) -> Bool {
        insets.trailing >= 44 && insets.trailing > insets.bottom
    }

    private var shell: some View {
        GeometryReader { room in
            let width = room.size.width
            ZStack {
                (Color.inkPage).overlay(Color.black.opacity(0.08)).ignoresSafeArea()
                // The river shown — and, while it is dragged aside, those beside it.
                ForEach(shown, id: \.river.id) { place, river in
                    RiverColumn(store: store, river: river, state: state, isCurrent: place == 0)
                        .frame(width: width)
                        .background(Color.inkPage)
                        .offset(x: CGFloat(place) * (width + 14) + state.swipe)
                        .zIndex(place == 0 ? 1 : 0)
                }
                // Past the last river: a new one, waiting.
                if state.swipe < 0, store.currentRiver == store.rivers.count - 1 {
                    VStack(spacing: 10) {
                        Image(systemName: "plus.square.on.square").font(.system(size: 34))
                        Text("New River").font(.headline)
                    }
                    .foregroundStyle(Color.inkSecondary)
                    .frame(width: width)
                    .offset(x: width + 14 + state.swipe)
                }
            }
            // A card carried anywhere over the river shown: one place for all of it, whichever river that is.
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { state.carry.origin = $0 }
            #if DEBUG
            .task { await PhoneProbe.run(store) }
            #endif
            .coordinateSpace(.named(PhoneCardMove.room))
            .onDrop(of: [PhoneCardMove.type], delegate: PhoneCardMove(store: store, carry: state.carry))
            // In from the left edge, as anywhere on the phone: back to where the reader was.
            .overlay(alignment: .leading) {
                if store.canGoBack {
                    Color.clear.frame(width: 16).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                            guard drag.translation.width > 70, abs(drag.translation.width) > abs(drag.translation.height) * 1.5 else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.snappy(duration: 0.28)) { store.goBack() }
                        })
                        .ignoresSafeArea(edges: .vertical)
                }
            }
            // A card carried to either edge, and held there: the river turns to the next, to be let go of in.
            .overlay {
                if state.carry.moving {
                    // Both, all the while it is carried, with a river beyond or none: one taken away
                    // from under the finger leaves the carry told of nothing more, wherever it goes.
                    HStack(spacing: 0) {
                        CarryEdge(store: store, state: state, step: -1, width: width)
                        Spacer(minLength: 0)
                        CarryEdge(store: store, state: state, step: 1, width: width)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: state.carry.moving)
            // A carry the app was never told the end of — let go of off the app — is given up after a while.
            .task(id: state.carry.held?.id) {
                while state.carry.held != nil, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if Date().timeIntervalSince(state.carry.seen) > 5 { state.carry.rest() }
                }
            }
            .environment(\.riverWidth, width)
            .environment(\.riverHeight, room.size.height)
            .environment(\.barOnSide, Self.barOnSide(room.safeAreaInsets))
            // The status bar down the right edge: the bar stands under it, in that column.
            .overlay(alignment: .bottomTrailing) {
                if Self.barOnSide(room.safeAreaInsets) {
                    PhoneBar(store: store, state: state, vertical: true)
                        .frame(width: room.safeAreaInsets.trailing)
                        .padding(.bottom, max(room.safeAreaInsets.bottom, 12))
                        .ignoresSafeArea(edges: [.trailing, .bottom])
                        .environment(\.riverHeight, room.size.height)
                }
            }
        }
        .foregroundStyle(Color.inkText)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in state.keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in state.keyboardUp = false }
        .fullScreenCover(item: $state.start) { mode in StartPage(store: store, mode: mode, state: state) }
        .fullScreenCover(isPresented: $state.showsOverview) { RiverOverview(store: store, state: state) }
        .fullScreenCover(isPresented: $state.showsCards) { CardsOverview(store: store, river: store.river, isShown: $state.showsCards) }
        // Pinched together, the river is seen whole.
        .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification < 0.75, !store.river.all.isEmpty { state.showsCards = true } })
        .sheet(isPresented: $state.showsSettings) { PhoneSettings(store: store) }
        // A river to move a card to, found by name.
        .sheet(item: Binding(get: { store.movingCards }, set: { store.movingCards = $0 })) { moving in
            let title = moving.ids.count == 1 ? moving.river.card(moving.ids[0]).map { "“\(store.label(path: $0.path, title: $0.title))”" } ?? "this card" : "\(moving.ids.count) cards"
            RiverPicker(store: store, river: moving.river, what: title) { target, copying in
                store.movingCards = nil
                store.move(moving.ids, from: moving.river, to: target, copying: copying)
            } cancel: { store.movingCards = nil }
            .padding(.top, 8)
            .presentationDetents([.medium, .large])
            .presentationBackground(Color.inkPaper)
        }
        // A note's pages read, over the river.
        // Over it on a phone; beside it, where the window is wide (above).
        .sheet(isPresented: Binding(get: { store.river.reading != nil && !isWide }, set: { if !$0, !isWide { store.river.reading = nil } })) {
            if let reading = store.river.reading {
                ReaderPanel(store: store, river: store.river, place: reading).id(reading.path).presentationDetents([.large])
            }
        }
        .sheet(item: Binding(get: { store.queryAsk }, set: { store.queryAsk = $0 })) { ask in QueryRiverEditor(store: store, ask: ask) }
        .sheet(item: Binding(get: { store.movingRows }, set: { store.movingRows = $0 })) { moving in MoveRowsSheet(store: store, moving: moving).presentationDetents([.medium, .large]) }
        .alert(state.naming?.name == nil ? "Save River" : "Rename River", isPresented: Binding(get: { state.naming != nil }, set: { if !$0 { state.naming = nil } })) {
            TextField("Name", text: $state.name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let river = state.naming { store.rename(river, to: state.name) } }
        } message: {
            Text("A named river is kept in the graph, on every device.")
        }
        .sensoryFeedback(.selection, trigger: store.currentRiver)
        // The widgets kept up as the graph changes — once it has settled a moment, and never from an index not yet read.
        .task(id: store.indexRevision) {
            guard store.indexRevision > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { Glances.refresh(store) }
        }
        // Asked by a widget or a control: taken up once the app is in front —
        // from the Lock Screen it is asked before it is unlocked, and can't listen yet.
        .onChange(of: PhoneSession.shared.asked, initial: true) { _, _ in takeAsk() }
        .onChange(of: scenePhase, initial: true) { _, _ in takeAsk() }
        .onChange(of: state.held.listening) { _, listening in if !listening { state.listensUntilTapped = false } }
    }

    /// What a widget or a control asked for, done — once the app is in front.
    private func takeAsk() {
        guard let asked = PhoneSession.shared.asked, scenePhase == .active else { return }
        PhoneSession.shared.asked = nil
        switch asked {
        case .toDos:
            // The tasks, over the river.
            UserDefaults.standard.set("is:task", forKey: StartPage.seedKey)
            state.start = .browse
        case .dictate:
            // Out of any card being written, and anything over the river: the bar, and its +, up.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            store.river.writing = nil
            state.start = nil
            state.showsCards = false
            state.showsOverview = false
            state.tucked = false
            state.listensUntilTapped = true
            // A moment for what was over the river to go, and the keyboard with it: then listening.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                state.held.begin(store: store)
            }
        }
    }

    /// The rivers on screen, each with its place: 0 the one shown, ±1 its neighbours while it is dragged.
    private var shown: [(place: Int, river: River)] {
        let current = min(max(store.currentRiver, 0), store.rivers.count - 1)
        var all = [(0, store.rivers[current])]
        if state.swipe > 0, current > 0 { all.append((-1, store.rivers[current - 1])) }
        if state.swipe < 0, current + 1 < store.rivers.count { all.append((1, store.rivers[current + 1])) }
        return all
    }
}

/// Either edge of the screen, while a card is carried: held over, the
/// river turns to the one beside it, and on, every moment it is held
/// there. Let go of over it, the card is put at the head of the river shown.
private struct CarryEdge: View {
    let store: GraphStore
    let state: PhoneState
    let step: Int
    let width: CGFloat
    @State private var isOver = false

    var body: some View {
        let next = store.currentRiver + step
        let beyond = store.rivers.indices.contains(next)
        ZStack {
            LinearGradient(colors: [Color.inkAccent.opacity(isOver ? 0.28 : 0.12), .clear], startPoint: step < 0 ? .leading : .trailing, endPoint: step < 0 ? .trailing : .leading)
            VStack(spacing: 6) {
                Image(systemName: step < 0 ? "chevron.left" : "chevron.right").font(.system(size: 15, weight: .semibold))
                if store.rivers.indices.contains(next) {
                    Text(store.title(of: store.rivers[next])).font(.caption2.weight(.semibold)).lineLimit(1).fixedSize()
                        .rotationEffect(.degrees(step < 0 ? -90 : 90))
                        .frame(width: 14, height: 120)
                }
            }
            .foregroundStyle(Color.inkAccent)
            .padding(step < 0 ? .leading : .trailing, 4)
            .frame(maxWidth: .infinity, alignment: step < 0 ? .leading : .trailing)
        }
        // No river beyond: nothing shown, but still there to be carried over.
        .opacity(beyond ? 1 : 0)
        .frame(width: 34)
        .contentShape(Rectangle())
        .ignoresSafeArea(edges: .vertical)
        .onDrop(of: [PhoneCardMove.type], delegate: Delegate(edge: self, isOver: $isOver))
    }

    /// Turns the river a step, as the bar swiped does — but at once, not
    /// sliding in: the card is held still over the edge, and the river under it is the next.
    @MainActor
    fileprivate func turn() {
        let to = store.currentRiver + step
        guard store.rivers.indices.contains(to) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        store.currentRiver = to
        // At once: what slides in while a card is held is not drawn until it is let go of.
        state.swipe = 0
    }

    private struct Delegate: DropDelegate {
        let edge: CarryEdge
        @Binding var isOver: Bool

        func dropEntered(info: DropInfo) {
            _ = edge.state.carry.current(info)
            isOver = true
            edge.state.edgeTurn?.cancel()
            edge.state.edgeTurn = Task { @MainActor in
                // Held there a moment: turned; held on, turned again.
                try? await Task.sleep(for: .seconds(0.55))
                while !Task.isCancelled {
                    edge.turn()
                    try? await Task.sleep(for: .seconds(0.9))
                }
            }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            _ = edge.state.carry.current(info)
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) {
            isOver = false
            edge.state.edgeTurn?.cancel()
        }

        func performDrop(info: DropInfo) -> Bool {
            isOver = false
            edge.state.edgeTurn?.cancel()
            let carry = edge.state.carry
            if let held = carry.current(info), held.river !== edge.store.river { _ = edge.store.bring(held.id, from: held.river, to: edge.store.river) }
            carry.end()
            edge.store.rememberRivers()
            return true
        }
    }
}

private struct RiverWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 390 }
private struct RiverHeightKey: EnvironmentKey { static let defaultValue: CGFloat = 700 }
private struct BarOnSideKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var riverWidth: CGFloat {
        get { self[RiverWidthKey.self] }
        set { self[RiverWidthKey.self] = newValue }
    }

    /// How tall the room the river is shown in is: the window's, as it is
    /// now — never the screen's, which an iPhone Duo opened or closed is
    /// not the size of.
    var riverHeight: CGFloat {
        get { self[RiverHeightKey.self] }
        set { self[RiverHeightKey.self] = newValue }
    }

    /// Whether the bar stands down the right edge, under the clock — an
    /// iPhone Duo folded, whose status bar is there — rather than at the foot.
    var barOnSide: Bool {
        get { self[BarOnSideKey.self] }
        set { self[BarOnSideKey.self] = newValue }
    }
}

/// One river: its cards one after another, read down.
struct RiverColumn: View {
    let store: GraphStore
    let river: River
    let state: PhoneState
    let isCurrent: Bool
    @Environment(\.barOnSide) private var barOnSide
    @State private var travelled: CGFloat = 0
    @State private var lastY: CGFloat = 0
    @State private var byHand = false
    /// Where the river was read to, kept and gone back to.
    @State private var scroll = RiverScroll()
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if river.all.isEmpty, river.query == nil {
                    ContentUnavailableView("Nothing Open", systemImage: "rectangle.stack", description: Text("Tap the river\u{2019}s name below to find a note, or + to start one."))
                        .padding(.top, 120)
                } else {
                    LazyVStack(spacing: 0) {
                        if let query = river.query {
                            Button { store.queryAsk = .edit(river) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(river.emblem.color?.color ?? Color.inkSecondary)
                                    Text(store.querySummary(of: river)).font(.footnote).foregroundStyle(Color.inkSecondary).lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("Edit").font(.footnote.weight(.medium)).foregroundStyle(Color.inkAccent)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.inkPaper))
                            }
                            .buttonStyle(.plain)
                            .padding(.bottom, Measures.foldedGap)
                            .padding(.horizontal, Measures.riverSides)
                        }
                        ForEach(river.all) { card in
                            PhoneCard(store: store, river: river, card: card)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { scroll.saw(card, at: $0, in: river) }
                                .opacity(state.carry.isCarried(card.id) ? 0.45 : 1)
                                .environment(\.cardCarry, state.carry)
                                // The room under it is its own, to be carried over: no gap between two cards is nowhere.
                                .padding(.bottom, card.folded ? Measures.foldedGap : Measures.cardGap)
                                // Where it stands, across the river's width: what a carried card is over.
                                .padding(.horizontal, Measures.riverSides)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PhoneCardMove.room)) } action: { [carry = state.carry] in carry.frames[card.id] = $0 }
                                .onDisappear { [carry = state.carry] in carry.frames[card.id] = nil }
                                .id(card.id)
                                .transition(.poof)
                        }
                    }
                    .padding(.vertical, Measures.riverEnds)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                    .animation(.snappy(duration: 0.28), value: river.all.map(\.id))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentInsets.top, y: $0.contentOffset.y) } action: { _, at in
                scroll.offset = at.y
                scroll.inset = at.x
            }
            // Shown again: back where it was read to.
            .task {
                try? await Task.sleep(for: .milliseconds(40))
                scroll.restore(river, proxy: proxy, position: $position)
            }
            .refreshable { _ = await store.syncAndWait() }
            // Pinched together, every card folds; apart, every one opens.
            .simultaneousGesture(MagnifyGesture().onEnded { pinch in
                if pinch.magnification < 0.8 { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(true) } }
                if pinch.magnification > 1.25 { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(false) } }
                store.rememberRivers()
            })
            .onScrollPhaseChange { _, phase in
                byHand = phase == .interacting || phase == .decelerating
                if phase == .idle { store.rememberRiversSoon() }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in follow(y) }
            // A card closed or folded: what is left is brought into sight, once it has settled.
            .onChange(of: river.settleTarget?.tick) { _, _ in
                guard let target = river.settleTarget?.card else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard river.card(target) != nil else { return }
                    withAnimation(.snappy(duration: 0.24)) { proxy.scrollTo(target) }
                }
            }
            .onChange(of: river.scrollTarget?.tick) { _, _ in
                guard let target = river.scrollTarget?.card else { return }
                // To the top of what shows — under the clock, not behind it.
                let top = UnitPoint(x: 0.5, y: 0.08)
                withAnimation(.snappy(duration: 0.24)) { proxy.scrollTo(target, anchor: top) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { withAnimation(.snappy(duration: 0.14)) { proxy.scrollTo(target, anchor: top) } }
            }
            .task(id: "\(store.indexRevision)|\(river.query ?? "")|\(river.hidden.count)|\(river.cards.count)") { store.find(for: river) }
            .sensoryFeedback(.impact(weight: .light), trigger: river.all.filter(\.folded).count)
            .sensoryFeedback(.impact(weight: .light), trigger: river.all.count)
            .safeAreaInset(edge: .bottom) {
                if isCurrent {
                    VStack(spacing: 8) {
                        SyncNotice(store: store)
                        PhoneUndo(store: store)
                        if !state.keyboardUp, river.writing == nil { PhoneBar(store: store, state: state, nameOnly: barOnSide) }
                    }
                    .padding(.bottom, 4)
                    .animation(.spring(duration: 0.38, bounce: 0.12), value: state.tucked)
                }
            }
        }
    }

    /// The bar tucks away as the river is read down by hand, and comes back as it is read up.
    private func follow(_ y: CGFloat) {
        defer { lastY = y }
        if y < 40 {
            travelled = 0
            if state.tucked { state.tucked = false }
            return
        }
        guard byHand else { return }
        let step = y - lastY
        travelled = (step > 0) == (travelled > 0) ? travelled + step : step
        if travelled > 24, !state.tucked { state.tucked = true }
        if travelled < -12, state.tucked { state.tucked = false }
    }
}

/// At the river's foot, a moment: syncing, then what the sync did.
struct SyncNotice: View {
    let store: GraphStore
    @State private var said: String?
    @State private var failed = false

    var body: some View {
        Syncing(store: store) { syncing in
            Group {
                if syncing, said == nil {
                    capsule {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: true)
                            .foregroundStyle(Color.inkAccent)
                        Text("Syncing…")
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let said {
                    capsule {
                        Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(failed ? .orange : .green)
                        Text(said).lineLimit(1)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: said)
            .animation(.snappy(duration: 0.25), value: syncing)
        }
        .onChange(of: store.lastSync) { _, _ in
            guard let report = store.lastReport, report.pulled > 0 || report.pushed else { return }
            show(report.pulled > 0 ? (report.pushed ? "Brought in \(report.pulled) changes, sent yours" : "Brought in \(report.pulled) changes") : "Sent your changes", failed: false)
        }
        .onChange(of: store.needsSignIn) { _, needs in if needs { show("Couldn\u{2019}t sync: sign in again", failed: true) } }
    }

    private func show(_ text: String, failed: Bool) {
        said = text
        self.failed = failed
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if said == text { said = nil }
        }
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(.footnote)
            .foregroundStyle(Color.inkSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// At the river's foot, a moment: what was just done, and Undo.
struct PhoneUndo: View {
    let store: GraphStore

    var body: some View {
        Group {
            if let offer = store.undoOffer {
                HStack(spacing: 12) {
                    Text(offer.said).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.inkSecondary)
                    Button("Undo") { withAnimation(.snappy) { _ = store.takeUndo() } }
                        .fontWeight(.semibold)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.inkAccent)
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular.interactive(), in: .capsule)
                .id(offer.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: store.undoOffer?.id)
    }
}

/// The glass bar at the foot: find, the river's name with everything
/// else behind its ⋯, and new. Dragged sideways it turns the river;
/// dragged up, it shows them all.
struct PhoneBar: View {
    let store: GraphStore
    let state: PhoneState
    /// Stood down the right edge, under the status bar: a column of buttons.
    var vertical = false
    /// At the foot while the column stands on the side: the river's name alone.
    var nameOnly = false
    @Environment(\.riverWidth) private var width
    @Environment(\.riverHeight) private var height
    @Namespace private var glass
    /// + held: what is said, into a new note.
    private var held: HeldDictation { state.held }
    /// + pressed, and since when: held long enough, dictating.
    @State private var pressed: Task<Void, Never>?
    /// + held long enough: let go, not a tap, even when it couldn't listen.
    @State private var wasHeld = false
    /// How long + is held, still, to be listening.
    private static let hold = 0.2
    /// A month of days, to go to one.
    @State private var showsCalendar = false
    /// The name was just held: its being let go is no tap.
    @State private var wasJumping = false

    private var river: River { store.river }

    var body: some View {
        if vertical { column } else { bar }
    }

    /// Down the right edge, under the clock, as Claude's app stands its
    /// rail: back and ⋯ apart, at the top; then one pill of where to go —
    /// find (and the rivers), today, every river — and a new note, today
    /// lit while today's card is the one in hand. The river's name stays
    /// at the foot.
    private var column: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                if store.canGoBack || store.canGoForward { back }
                more.frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: .circle)
                Color.clear.frame(height: 14)
                VStack(spacing: 2) {
                    railButton("magnifyingglass", "Find, and the Rivers") { state.start = .find }
                    today(inPill: true)
                    railButton("square.on.square", "All Rivers") { state.showsOverview = true }
                    new(inPill: true)
                }
                .padding(4)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .foregroundStyle(Color.inkAccent)
        }
        .overlay(alignment: .bottomTrailing) {
            if let said = held.problem ?? (held.listening ? (state.listensUntilTapped ? "Listening. Tap + to keep it." : "Let go to keep it, or slide up to give it up.") : nil) {
                HeardBubble(text: said, quiet: held.problem == nil)
                    .frame(width: 260)
                    .padding(.trailing, 58)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: held.problem != nil || held.listening)
        .fullScreenCover(isPresented: $showsCalendar) {
            BottomCard {
                CalendarPopover(store: store) { title in
                    showsCalendar = false
                    withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: river.selected) }
                }
            }
        }
    }

    /// Back to where the reader was: tapped, a step; held, where they have
    /// been — and forward again, if they had gone back. Gone all the way
    /// back, it turns: forward, a step.
    private var back: some View {
        let backward = store.canGoBack
        return Menu {
            if store.canGoForward, backward {
                Button("Forward", systemImage: "chevron.right") { withAnimation(.snappy(duration: 0.28)) { store.goForward() } }
                Divider()
            }
            ForEach(Array(store.backPlaces.reversed().enumerated()), id: \.element.id) { index, place in
                Button(place.title) { withAnimation(.snappy(duration: 0.28)) { store.goBack(index + 1) } }
            }
        } label: {
            Image(systemName: backward ? "chevron.left" : "chevron.right").font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48).contentShape(Circle())
        } primaryAction: {
            withAnimation(.snappy(duration: 0.28)) { if backward { store.goBack() } else { store.goForward() } }
        }
        .menuIndicator(.hidden)
        .foregroundStyle(Color.inkAccent)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(backward ? "Back" : "Forward")
        .accessibilityHint("Hold for where you have been")
    }

    /// One of the rail's pill: a symbol, lit or not.
    private func railButton(_ symbol: String, _ name: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.inkAccent.opacity(lit ? 0.16 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    /// Whether today's card is the one in hand: the rail lights Today.
    private var atToday: Bool {
        guard let id = river.selected, let card = river.card(id) else { return false }
        return card.path == "daily/\(Days.name(Date())).md"
    }

    /// Today: tapped, today's note; held, any date. In the rail's pill, no glass of its own.
    private func today(inPill: Bool) -> some View {
        Image(systemName: "calendar").font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48)
            .background(Circle().fill(Color.inkAccent.opacity(inPill && atToday ? 0.16 : 0)))
            .contentShape(Circle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.28)) { store.open(name: Days.name(Date()), after: river.selected) }
                store.rememberRivers()
            }
            .onLongPressGesture(minimumDuration: 0.4) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showsCalendar = true
            }
            .accessibilityLabel("Today")
            .accessibilityHint("Hold to go to another date")
            .accessibilityAddTraits(.isButton)
            .modifier(OwnGlass(on: !inPill))
    }

    /// At the foot: today, the river's name — to find a note, or go
    /// elsewhere — and a new note.
    private var bar: some View {
        GlassEffectContainer(spacing: 8) {
            if state.tucked {
                // Tucked: the river's name alone, small — tapped, the bar is back.
                Text(store.title(of: river))
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .frame(maxWidth: width * 0.6)
                    .fixedSize()
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("name", in: glass)
                    .offset(y: 14)
                    .onTapGesture { state.tucked = false }
                    .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                        if drag.translation.height > 18, abs(drag.translation.height) > abs(drag.translation.width) {
                            withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(true) }
                            store.rememberRivers()
                        }
                    })
                    .foregroundStyle(Color.inkSecondary)
            } else {
                HStack(spacing: 8) {
                    // Back, while there is somewhere to go back to — or forward, gone all the way back.
                    if store.canGoBack || store.canGoForward, !nameOnly { back.transition(.scale.combined(with: .opacity)) }
                    // Today: tapped, today's note; held, any date. (Finding is the river's name, beside it.)
                    if !nameOnly { Image(systemName: "calendar").font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .onTapGesture {
                            withAnimation(.snappy(duration: 0.28)) { store.open(name: Days.name(Date()), after: river.selected) }
                            store.rememberRivers()
                        }
                        .onLongPressGesture(minimumDuration: 0.4) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showsCalendar = true
                        }
                        .accessibilityLabel("Today")
                        .accessibilityHint("Hold to go to another date")
                        .accessibilityAddTraits(.isButton)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("find", in: glass)
                    .highPriorityGesture(turning) }
                    HStack(spacing: 0) {
                        if !nameOnly { more }
                        Button { if !wasJumping { state.start = .find } } label: {
                            HStack(spacing: 6) {
                                let emblem = Emblem(title: store.title(of: river), icon: river.icon, color: river.color, letter: false)
                                if emblem.isShown { EmblemView(emblem, size: 15, style: .plain, quiet: Color.inkSecondary) }
                                Text(store.title(of: river)).font(.callout.weight(.semibold)).lineLimit(1).foregroundStyle(Color.inkText)
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if !nameOnly { Color.clear.frame(width: 46, height: 48) }
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("name", in: glass)
                    // Before the taps on it: a drag turns the river, and opens nothing.
                    .highPriorityGesture(turning)
                    // Held: the river's cards, all at once, to go to one.
                    .simultaneousGesture(holding)
                    if !nameOnly { new.glassEffectID("new", in: glass) }
                }
                .frame(height: 48)
                .padding(.horizontal, 14)
                .foregroundStyle(Color.inkAccent)
            }
        }
        // Over it while + is held, what is heard as it comes; or, for a
        // moment, why it can't listen.
        .overlay(alignment: .bottom) {
            // What is said is written in the note itself: over the bar is only how to end it.
            if let said = held.problem ?? (held.listening ? (state.listensUntilTapped ? "Listening. Tap + to keep it." : "Let go to keep it, or slide up to give it up.") : nil) {
                HeardBubble(text: said, quiet: held.problem == nil)
                    .padding(.horizontal, 14)
                    // Its foot a little above the bar's top.
                    .padding(.bottom, 48 + 12)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: held.problem != nil || held.listening)
        .fullScreenCover(isPresented: $showsCalendar) {
            BottomCard {
                CalendarPopover(store: store) { title in
                    showsCalendar = false
                    state.tucked = false
                    withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: river.selected) }
                }
            }
        }
        // Something came over the app — asked whether it may listen, a call — and the finger's lifting may never be told: given up.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            pressed?.cancel()
            pressed = nil
            if held.listening { held.end(cancelled: true, store: store) }
        }
    }

    /// A new note, at a tap. Held, a microphone: what is said is heard,
    /// and let go, kept as a new note — or, slid well up from the + first,
    /// given up.
    private var new: some View { new(inPill: false) }

    private func new(inPill: Bool) -> some View {
        Image(systemName: held.listening ? "mic.fill" : "plus")
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(held.listening ? Color.red : Color.inkAccent)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 48, height: 48)
            .contentShape(.circle)
            .modifier(OwnGlass(on: !inPill))
            // UIKit's, not SwiftUI's: told the moment the finger lands, so
            // that the hold is as long as it says.
            .gesture(Press { phase in
                switch phase {
                case .down:
                    guard pressed == nil, !held.listening else { return }
                    wasHeld = false
                    // Held still a moment: listening.
                    pressed = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(Self.hold))
                        guard !Task.isCancelled else { return }
                        wasHeld = true
                        held.begin(store: store)
                    }
                case .up(let moved):
                    pressed?.cancel()
                    pressed = nil
                    if held.listening {
                        held.end(cancelled: moved.height < -80, store: store)
                    } else if !wasHeld, abs(moved.width) < 20, abs(moved.height) < 20 {
                        withAnimation(.snappy(duration: 0.28)) { _ = store.newNote() }
                    }
                case .taken:
                    // Taken away — an alert over it, a call: given up.
                    pressed?.cancel()
                    pressed = nil
                    if held.listening { held.end(cancelled: true, store: store) }
                }
            })
            .accessibilityElement()
            .accessibilityLabel("New Note")
            .accessibilityHint("Hold to dictate a new note")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { withAnimation(.snappy(duration: 0.28)) { _ = store.newNote() } }
    }

    /// The name held still a moment: the river's overview — its cards, to go to one.
    private var holding: some Gesture {
        LongPressGesture(minimumDuration: 0.3, maximumDistance: 10)
            .onEnded { _ in
                guard !river.all.isEmpty else { return }
                // The button under the finger hears of the lifting after this: it is no tap.
                wasJumping = true
                state.swipe = 0
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                state.showsCards = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { wasJumping = false }
            }
    }

    /// The bar dragged: the river follows the finger, and past the middle
    /// gives way to the next. Dragged up, the rivers are all shown.
    private var turning: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { drag in
                // The name is held, and its notes swept over: the river stays where it is.
                guard !wasJumping else { return }
                guard abs(drag.translation.width) >= abs(drag.translation.height) else { return }
                var x = drag.translation.width
                // Before the first river there is nothing: it gives a little, and no more.
                if x > 0, store.currentRiver == 0 { x /= 3 }
                if x < 0, store.currentRiver == store.rivers.count - 1, river.all.isEmpty, river.query == nil { x /= 3 }
                state.swipe = x
            }
            .onEnded { drag in
                guard !wasJumping else { return }
                if drag.translation.height < -24, abs(drag.translation.height) > abs(drag.translation.width) {
                    state.swipe = 0
                    state.showsOverview = true
                    return
                }
                let x = drag.translation.width, thrown = drag.predictedEndTranslation.width
                let step = x < 0 ? 1 : -1
                let past = abs(x) > width * 0.4 || (abs(thrown) > width * 0.5 && (thrown < 0) == (x < 0))
                let to = store.currentRiver + step
                guard past, abs(x) >= abs(drag.translation.height), to >= 0, to < store.rivers.count || !(river.all.isEmpty && river.query == nil) else {
                    withAnimation(.interpolatingSpring(stiffness: 260, damping: 28)) { state.swipe = 0 }
                    return
                }
                // The next river slides in the rest of the way: it is shown from where the finger left it.
                let page = width + 14
                if to >= store.rivers.count { store.newRiver() } else { store.currentRiver = to }
                if state.carry.moving {
                    // A card held meanwhile, by another finger: at once — what slides in while it is held is not drawn until it is let go of.
                    state.swipe = 0
                } else {
                    state.swipe = x + CGFloat(step) * page
                    withAnimation(.interpolatingSpring(stiffness: 260, damping: 30)) { state.swipe = 0 }
                }
                state.tucked = false
            }
    }

    private var syncSaid: String {
        switch store.sync {
        case .idle: return "Not synced yet"
        case .syncing: return "Syncing…"
        case .synced(let at): return "Synced \(Date(timeIntervalSince1970: at).formatted(.relative(presentation: .named)))"
        case .failed(let message, _, _): return "Last sync failed: \(message)"
        }
    }

    private var more: some View {
        Menu {
            if !store.conflicted.isEmpty {
                Button("\(store.conflicted.count) to Review", systemImage: "exclamationmark.triangle") { for page in store.conflicted { store.open(page: page) } }
            }
            if !river.places.isEmpty {
                Menu("Back To", systemImage: "chevron.backward") {
                    ForEach(river.places) { place in
                        Button(store.label(path: place.path, title: place.title), systemImage: store.emblem(path: place.path, title: place.title).symbol ?? "doc.text") {
                            withAnimation(.snappy(duration: 0.28)) { store.goBack(to: place, in: river) }
                        }
                    }
                }
            }
            if !river.all.isEmpty { Button("Overview", systemImage: "square.grid.2x2") { state.showsCards = true } }
            if store.rivers.count > 1 { Button("All Rivers", systemImage: "square.on.square") { state.showsOverview = true } }
            Section {
                Button("Go to Date…", systemImage: "calendar.badge.clock") { showsCalendar = true }
                // One kind of to-do: a box, - [ ], at the top of today.
                Button("New To-Do", systemImage: "circle") {
                    withAnimation(.snappy(duration: 0.28)) { _ = store.writeAtTopOfToday(todo: true) }
                }
                Button("New Note from Pasteboard", systemImage: "doc.on.clipboard") { store.newNoteFromPasteboard() }
                    .disabled(!UIPasteboard.general.hasStrings && !UIPasteboard.general.hasImages)
                if river.all.contains(where: { !$0.folded }) {
                    Button("Fold All", systemImage: "rectangle.compress.vertical") { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(true) }; store.rememberRivers() }
                } else {
                    Button("Unfold All", systemImage: "rectangle.expand.vertical") { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(false) }; store.rememberRivers() }
                }
                Button("Close All Cards", systemImage: "rectangle.stack.badge.minus") { withAnimation(.snappy(duration: 0.28)) { store.closeAll(in: river) } }
            }
            Menu("River", systemImage: "square.stack") {
                ForEach(Array(store.rivers.enumerated()), id: \.element.id) { index, one in
                    Button { store.currentRiver = index } label: {
                        if index == store.currentRiver { Label(store.title(of: one), systemImage: "checkmark") } else { Text(store.title(of: one)) }
                    }
                }
                Section {
                    Button("New River", systemImage: "plus") { store.newRiver() }
                    Button(river.name == nil ? "Save River…" : "Rename River…", systemImage: "square.and.arrow.down") {
                        state.name = river.name ?? ""
                        state.naming = river
                    }
                    if let name = river.name {
                        Button("Copy Link to River", systemImage: "link") { UIPasteboard.general.string = "[[rivers/\(name)]]" }
                    }
                    Button("Saved Rivers…", systemImage: "tray.full") { state.start = .browse }
                }
                Section {
                    Button("New Query River…", systemImage: "line.3.horizontal.decrease.circle") { store.queryAsk = .new }
                    Button(river.query == nil ? "Fill from Query…" : "Edit River Query…", systemImage: "slider.horizontal.3") { store.queryAsk = .edit(river) }
                }
                if store.rivers.count > 1 {
                    Button("Close River", systemImage: "xmark", role: .destructive) { store.closeRiver(at: store.currentRiver) }
                }
            }
            Section {
                Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { store.syncNow() }
                Text(syncSaid)
                Button("Settings…", systemImage: "gearshape") { state.showsSettings = true }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).frame(width: 46, height: 48)
                .overlay(alignment: .topTrailing) {
                    if !store.conflicted.isEmpty { Circle().fill(.orange).frame(width: 7, height: 7).offset(x: -8, y: 10) }
                }
                .contentShape(Rectangle())
        }
    }
}
#endif

#if os(iOS)
/// A button's own glass, a circle — or none, standing in a pill of glass.
private struct OwnGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.glassEffect(.regular.interactive(), in: .circle) } else { content }
    }
}
#endif
