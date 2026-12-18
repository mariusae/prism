#if os(iOS)
import Prism
import PrismEmblem
import SwiftUI
import UIKit

/// What the shell is showing over the river, if anything.
@MainActor
@Observable
final class PhoneState {
    /// Whether a note is being found, over the river: ⌘K.
    var finds = false
    /// Whether the river has slid away to show the Rivers page under it.
    /// Where the rivers stand beside the river, asking this shows them there.
    var showsRivers = false
    /// Whether the window is wide enough for the rivers to stand beside the
    /// river, as a sidebar: an iPhone Duo opened, on its side, or an iPad.
    var riversBeside = false
    /// Whether the rivers beside the river are shown, or put away.
    var sidebarShown = true

    /// The rivers, shown or put away: beside the river where there is room, else under it.
    func toggleRivers() {
        if riversBeside { sidebarShown.toggle() } else { showsRivers.toggle() }
    }

    /// Whether the rivers are in sight.
    var riversShown: Bool { riversBeside ? sidebarShown : showsRivers }
    /// Whether the river shown is seen whole: its cards as tiles.
    var showsCards = false
    var showsSettings = false
    /// The bar drawn small, while the river is read down.
    var tucked = false
    var keyboardUp = false

    /// A note to be found: the box over the river, the keyboard up.
    func find() { withAnimation(.easeOut(duration: 0.16)) { finds.toggle() } }

    /// How far the river has been dragged aside, to show the Rivers page under it.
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

/// Weft on the phone: one river at a time, over the list of them all —
/// slid aside from the left edge, as Mail's mailboxes are, to choose
/// another — and everything else reached from the one glass bar at the foot.
struct PhoneShell: View {
    let store: GraphStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = PhoneState()
    /// Whether the window is wide enough for two panes: an iPhone Duo
    /// opened, an iPad. A note's pages are then read beside the river,
    /// not over it.
    @State private var isWide = false
    /// Whether the river is being dragged in from the left edge: false again however the drag stops.
    @GestureState private var edgeDragging = false
    /// Whether the page read beside the river fills the window for now.
    @State private var readerFull = false
    /// The page read beside the river, kept as it fills the window and goes back.
    @State private var readerWeb = ReaderKeeper()

    /// How wide a window is, at least, to be read beside.
    static let twoPanes: CGFloat = 600
    /// How wide the rivers are, beside the river.
    static let sidebarWidth: CGFloat = 280

    /// Whether the rivers stand beside the river in a window of this size:
    /// on its side, wide, and tall enough to be no phone turned — an iPhone
    /// Duo opened (867 × 635) or an iPad, not an iPhone on its side (956 × 440).
    static func riversBeside(_ size: CGSize) -> Bool { size.width > size.height && size.width >= 800 && size.height >= 560 }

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
            let beside = Self.riversBeside(room.size)
            let sidebar = beside && state.sidebarShown ? Self.sidebarWidth : 0
            let width = room.size.width - sidebar
            HStack(spacing: 0) {
            // Wide, and on its side: every river, standing beside the river, as an iPad's sidebar.
            if sidebar > 0 {
                StartPage(store: store, state: state)
                    .frame(width: sidebar - 1)
                    .transition(.move(edge: .leading))
                Rectangle().fill(Color.inkRule).frame(width: 1).ignoresSafeArea()
            }
            ZStack {
                (Color.inkPage).ignoresSafeArea()
                // Under the river: every river, to choose one — shown as the river slides away.
                if state.showsRivers || state.swipe > 0 {
                    StartPage(store: store, state: state)
                        .frame(width: width)
                        .offset(x: state.showsRivers ? 0 : -width * 0.25 + state.swipe / 4)
                        .overlay(Color.black.opacity(state.showsRivers ? 0 : 0.08 * (1 - min(state.swipe / width, 1))).allowsHitTesting(false))
                }
                RiverColumn(store: store, river: store.river, state: state, isCurrent: true)
                    .id(store.river.id)
                    .frame(width: width)
                    .background(Color.inkPage)
                    .shadow(color: .black.opacity(state.showsRivers || state.swipe > 0 ? 0.12 : 0), radius: 12)
                    .offset(x: (state.showsRivers ? width + 14 : 0) + state.swipe)
                    .allowsHitTesting(!state.showsRivers)
            }
            .frame(width: width)
            }
            .onChange(of: beside, initial: true) { _, now in
                state.riversBeside = now
                // Room for the rivers beside it: they are there, and not under it.
                if now { state.showsRivers = false }
            }
            // Asked for where they stand beside the river: shown there.
            .onChange(of: state.showsRivers) { _, shown in
                if shown, state.riversBeside {
                    state.showsRivers = false
                    withAnimation(.snappy(duration: 0.3)) { state.sidebarShown = true }
                }
            }
            // A card carried anywhere over the river shown: one place for all of it, whichever river that is.
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { state.carry.origin = $0 }
            #if DEBUG
            .task { await PhoneProbe.run(store) }
            #endif
            .coordinateSpace(.named(PhoneCardMove.room))
            .onDrop(of: [PhoneCardMove.type], delegate: PhoneCardMove(store: store, carry: state.carry))
            // In from the left edge, as anywhere on the phone: the river slides away, and every river is under it.
            .overlay(alignment: .leading) {
                if !state.showsRivers, !beside {
                    Color.clear.frame(width: 18).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .updating($edgeDragging) { _, now, _ in now = true }
                            .onChanged { drag in state.swipe = max(drag.translation.width, 0) }
                            .onEnded { drag in PhoneShell.slide(state, drag: drag, width: width) })
                        .ignoresSafeArea(edges: .vertical)
                }
            }
            .onChange(of: edgeDragging) { _, now in if !now { PhoneShell.dragStopped(state) } }
            // The window's width changed — the Duo opened or folded — with the river aside: back in place.
            .onChange(of: width) { PhoneShell.dragStopped(state) }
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
        // ⌘K, at a keyboard.
        .background { Button("Find") { state.find() }.keyboardShortcut("k", modifiers: .command).opacity(0).accessibilityHidden(true).allowsHitTesting(false) }
        .overlay { if state.finds { PhoneFind(store: store, isShown: $state.finds).transition(.opacity.combined(with: .offset(y: 12))) } }
        .foregroundStyle(Color.inkText)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in state.keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in state.keyboardUp = false }
        .fullScreenCover(isPresented: $state.showsCards) { CardsOverview(store: store, river: store.river, isShown: $state.showsCards) }
        // Pinched together, the river is seen whole.
        .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification < 0.75, !store.river.all.isEmpty { state.showsCards = true } })
        .sheet(isPresented: $state.showsSettings) { PhoneSettings(store: store) }
        // A river to move a card to, found by name.
        .sheet(item: Binding(get: { store.movingCards }, set: { store.movingCards = $0 })) { moving in
            let title = moving.ids.count == 1 ? moving.river.card(moving.ids[0]).map { "“\(store.title(of: $0.path, or: $0.title))”" } ?? "this card" : "\(moving.ids.count) cards"
            RiverPicker(store: store, river: moving.river, what: title) { target, copying in
                store.movingCards = nil
                store.move(moving.ids, from: moving.river, to: target, copying: copying)
            } cancel: { store.movingCards = nil }
            .padding(.top, 8)
            .presentationDetents([.medium, .large])
            .presentationBackground(Color.inkPaper)
        }
        .fullScreenCover(item: Binding(get: { store.viewing }, set: { store.viewing = $0 })) { PhoneViewer(store: store, viewing: $0) }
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
            withAnimation(.snappy(duration: 0.3)) { state.showsRivers = true }
        case .dictate:
            // Out of any card being written, and anything over the river: the bar, and its +, up.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            store.river.writing = nil
            state.finds = false
            state.showsCards = false
            state.showsRivers = false
            state.tucked = false
            state.listensUntilTapped = true
            // A moment for what was over the river to go, and the keyboard with it: then listening.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                state.held.begin(store: store)
            }
        }
    }

    /// A drag given up without an end — taken by the system's own edge
    /// gesture, or the window changing size under it, as an iPhone Duo
    /// opened — leaves the river where it was: put back.
    static func dragStopped(_ state: PhoneState) {
        guard state.swipe != 0 else { return }
        withAnimation(.interpolatingSpring(stiffness: 260, damping: 30)) { state.swipe = 0 }
    }

    /// The river let go of, dragged aside: past a third of the way, or thrown, it goes, and the rivers are shown; else it comes back.
    static func slide(_ state: PhoneState, drag: DragGesture.Value, width: CGFloat) {
        let past = drag.translation.width > width * 0.33 || drag.predictedEndTranslation.width > width * 0.6
        if past { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        withAnimation(.interpolatingSpring(stiffness: 260, damping: 30)) {
            state.swipe = 0
            if past { state.showsRivers = true }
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
    @Environment(\.riverWidth) private var riverWidth
    @Environment(\.riverHeight) private var riverHeight
    /// Whether the timeline has been brought to the day it opens on.
    @State private var placed = false
    /// The status bar's room at the top: none on an iPhone Duo folded, whose status bar runs down the side.
    @State private var topInset: CGFloat = 0
    @State private var travelled: CGFloat = 0
    @State private var lastY: CGFloat = 0
    @State private var byHand = false
    /// The months at the right edge of the timeline: shown as it is scrolled, or held; gone a moment after.
    @State private var scrubberShown = false
    @State private var scrubberHeld = false
    /// Where the river was read to, kept and gone back to.
    @State private var scroll = RiverScroll()
    @State private var position = ScrollPosition()
    /// Read down past its title: the river is named by its icon, in the corner.
    @State private var pastTitle = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if isCurrent { title }
                if river.all.isEmpty, river.query == nil {
                    ContentUnavailableView("Nothing Open", systemImage: "rectangle.stack", description: Text("Tap the magnifying glass to find a note, or + to start one."))
                        .padding(.top, 80)
                } else {
                    LazyVStack(spacing: 0) {
                        if river.query != nil, !river.isTimeline {
                            Button { store.queryAsk = .edit(river) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(store.emblem(of: river).color?.color ?? Color.inkSecondary)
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
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: {
                                    scroll.saw(card, at: $0, in: river, top: river.isTimeline ? 40 : 0)
                                    if !scroll.isLanding { river.sawDay(card, at: $0, top: 44) }
                                }
                                .opacity(state.carry.isCarried(card.id) ? 0.45 : 1)
                                .environment(\.cardCarry, state.carry)
                                // The room under it is its own, to be carried over: no gap between two cards is nowhere.
                                .modifier(RoomUnder(card: card, river: river))
                                // Where it stands, across the river's width: what a carried card is over.
                                .padding(.horizontal, Measures.riverSides)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PhoneCardMove.room)) } action: { [carry = state.carry] in carry.frames[card.id] = $0 }
                                .onDisappear { [carry = state.carry] in carry.frames[card.id] = nil }
                                .id(card.id)
                                .transition(.poof)
                        }
                    }
                    .padding(.top, Measures.riverEnds)
                    // Under the last of the days, room for today to stand at the top.
                    .padding(.bottom, river.isTimeline ? max(riverHeight - 200, Measures.riverEnds) : Measures.riverEnds)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                    .animation(.snappy(duration: 0.28), value: river.all.map(\.id))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            // The timeline's own bar, the months, stands where the scroller would.
            .scrollIndicators(river.isTimeline ? .hidden : .automatic)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentInsets.top, y: $0.contentOffset.y) } action: { _, at in
                scroll.offset = at.y
                scroll.inset = at.x
                river.scrolledTo(at.y + at.x)
            }
            // Shown again: back where it was read to.
            .task {
                try? await Task.sleep(for: .milliseconds(40))
                if river.isTimeline { return scroll.openDays(river, proxy: proxy, position: $position, top: 40) { placed = true } }
                scroll.restore(river, proxy: proxy, position: $position)
            }
            // Days found since, over what is read: it stays where it is.
            .onChange(of: river.all.map(\.id)) { _, _ in
                if river.isTimeline, placed { scroll.openDays(river, proxy: proxy, position: $position, top: 40) {} }
            }
            // The days not seen till they stand where they are opened.
            .opacity(river.isTimeline && !placed ? 0 : 1)
            .refreshable { _ = await store.syncAndWait() }
            // Pinched together, every card folds; apart, every one opens.
            .simultaneousGesture(MagnifyGesture().onEnded { pinch in
                if pinch.magnification < 0.8 { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(true) } }
                if pinch.magnification > 1.25 { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(false) } }
                store.rememberRivers()
            })
            .onScrollPhaseChange { _, phase in
                byHand = phase == .interacting || phase == .decelerating
                if phase == .interacting { scroll.letGo() }
                if phase == .idle { store.rememberRiversSoon() }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                follow(y)
                let past = y > 40
                if past != pastTitle { withAnimation(.spring(duration: 0.32, bounce: 0.18)) { pastTitle = past } }
            }
            // Read down past the title: the river's icon, in the corner, stands for it.
            .overlay(alignment: .topLeading) {
                if isCurrent, pastTitle {
                    HStack(spacing: 8) {
                        Button { withAnimation(.snappy(duration: 0.3)) { state.showsRivers = true } } label: {
                            EmblemView(store.emblem(of: river), size: 22, quiet: Color.inkSecondary)
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel(store.title(of: river))
                        .accessibilityHint("Shows every river")
                        // Beside it, over the days: the month being read, and the way back to today.
                        if river.isTimeline { PhoneMonth(store: store, river: river, overDays: true) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, cornerTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // Placed from the window's top, not under the status bar: beside the clock, where there is room.
                    .ignoresSafeArea(edges: .top)
                    .transition(.scale(scale: 0.4, anchor: .topLeading).combined(with: .opacity))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
            // At the right edge of the timeline, the months, while it is scrolled by hand: dragged along, it goes with them.
            .overlay(alignment: .trailing) {
                if river.isTimeline, placed, scrubberShown || scrubberHeld {
                    TimeScrubber(river: river, holding: $scrubberHeld)
                        .padding(.top, 64)
                        .padding(.bottom, 96)
                        .padding(.trailing, 4)
                        .transition(.opacity.combined(with: .offset(x: 12)))
                }
            }
            .onChange(of: byHand || scrubberHeld) { _, moving in
                if moving { return withAnimation(.easeOut(duration: 0.18)) { scrubberShown = true } }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.6))
                    guard !byHand, !scrubberHeld else { return }
                    withAnimation(.easeIn(duration: 0.3)) { scrubberShown = false }
                }
            }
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
                // A day, its name clear of the month over it.
                if river.isTimeline { return scroll.land(on: target, in: river, proxy: proxy, position: $position, top: 40, near: river.isNear(target) && !river.scrubbing) }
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
                        UndoPill(store: store)
                        if !state.keyboardUp, river.writing == nil, !barOnSide { PhoneBar(store: store, state: state) }
                    }
                    .padding(.bottom, 4)
                    .animation(.spring(duration: 0.38, bounce: 0.12), value: state.tucked)
                }
            }
        }
    }

    /// How far down the corner's icon stands, from the window's top. Where
    /// the clock is at the right — an iPhone Duo opened, wide — on the
    /// status bar's middle, beside it; with no status bar at the top — the
    /// Duo folded — a little in from the edge; else just under the status bar.
    private var cornerTop: CGFloat {
        if topInset < 24 { return topInset + 12 }
        if riverWidth >= PhoneShell.twoPanes { return max((topInset - 40) / 2, 4) }
        return topInset + 2
    }

    /// The river's name, at its top: tapped, every river. Read down past,
    /// it gives way to the river's icon in the corner.
    private var title: some View {
        Button { withAnimation(.snappy(duration: 0.3)) { state.showsRivers = true } } label: {
            HStack(spacing: 10) {
                // Quieter than the cards' own titles: what is read is in them.
                EmblemView(store.emblem(of: river), size: 22, quiet: Color.inkSecondary)
                Text(store.title(of: river))
                    .font(.headline)
                    .italic(river.name == nil)
                    .lineLimit(1)
                    .foregroundStyle(Color.inkSecondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) { if river.isTimeline { PhoneMonth(store: store, river: river) } }
        .padding(.horizontal, Measures.riverSides + 4)
        // No status bar over it — the Duo folded: room from the window's edge all the same.
        .padding(.top, topInset < 24 ? 22 : 6)
        .padding(.bottom, 2)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .opacity(pastTitle ? 0 : 1)
        .scaleEffect(pastTitle ? 0.85 : 1, anchor: .leading)
        .accessibilityHint("Shows every river")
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
    /// Whether the bar is being dragged: false again however the drag stops.
    @GestureState private var turningNow = false

    /// The day it is, for the number Home shows: told again at midnight.
    @State private var dayNow = Date()

    private var river: River { store.river }

    var body: some View {
        Group { if vertical { column } else { bar } }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in dayNow = Date() }
            .onChange(of: turningNow) { _, now in if !now { PhoneShell.dragStopped(state) } }
    }

    /// Down the right edge, under the clock, as Claude's app stands its
    /// rail: back and ⋯ apart, at the top; then one pill of where to go —
    /// Home, the rivers, finding — and a new note, Home lit while it is
    /// shown, the rivers while they are. It
    /// has the column to itself, with nothing read under it: flat, not glass,
    /// and grey but for the place shown and the +.
    private var column: some View {
        VStack(spacing: 10) {
            if store.canGoBack || store.canGoForward { back(inRail: true) }
            more.frame(width: 48, height: 48).modifier(RailFace(shape: Circle()))
            Color.clear.frame(height: 14)
            VStack(spacing: 2) {
                homeMenu {
                    Image(systemName: homeSymbol).contentTransition(.symbolEffect(.replace)).font(.system(size: 18, weight: .medium))
                        .frame(width: 48, height: 48)
                        .modifier(RailLight(lit: homeLit))
                        .contentShape(Circle())
                }
                railButton("sidebar.left", "Rivers", lit: state.riversShown) {
                    withAnimation(.snappy(duration: 0.3)) { state.toggleRivers() }
                }
                railButton("magnifyingglass", "Find") { state.find() }
                new(inPill: true)
            }
            .padding(4)
            .modifier(RailFace(shape: Capsule()))
        }
        .foregroundStyle(Color.inkSecondary)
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
                CalendarPopover(store: store, from: store.river.calendarDay) { title in
                    showsCalendar = false
                    withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: river.selected) }
                }
            }
        }
    }

    /// Back to where the reader was: tapped, a step; held, where they have
    /// been — and forward again, if they had gone back. Gone all the way
    /// back, it turns: forward, a step.
    private var back: some View { back(inRail: false) }

    private func back(inRail: Bool) -> some View {
        let backward = store.canGoBack
        return Menu {
            if store.canGoForward, backward {
                Button("Forward", systemImage: "chevron.right") { withAnimation(.snappy(duration: 0.28)) { store.goForward() } }
                Divider()
            }
            ForEach(Array(store.backPlaces.reversed().enumerated()), id: \.element.id) { index, place in
                Button(store.title(of: place)) { withAnimation(.snappy(duration: 0.28)) { store.goBack(index + 1) } }
            }
        } label: {
            Image(systemName: backward ? "chevron.left" : "chevron.right").font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48).contentShape(Circle())
        } primaryAction: {
            withAnimation(.snappy(duration: 0.28)) { if backward { store.goBack() } else { store.goForward() } }
        }
        .menuIndicator(.hidden)
        .foregroundStyle(inRail ? Color.inkSecondary : Color.inkAccent)
        .modifier(OwnGlass(on: !inRail))
        .modifier(RailFace(shape: Circle(), on: inRail))
        .accessibilityLabel(backward ? "Back" : "Forward")
        .accessibilityHint("Hold for where you have been")
    }

    /// One of the rail's pill: a symbol, lit or not.
    private func railButton(_ symbol: String, _ name: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .frame(width: 48, height: 48)
                .modifier(RailLight(lit: lit))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    /// Whether Home is the river shown.
    private var atHome: Bool { river.name == GraphStore.homeRiver }

    /// The rail lights one place at a time: the rivers, or Home.
    private var homeLit: Bool { atHome && !state.showsRivers }

    /// Home is a house — and, at Home, today: a calendar's leaf with the day's number on it.
    private var homeSymbol: String { homeLit ? "\(Calendar.current.component(.day, from: dayNow)).calendar" : "house" }

    /// Home, from another river or from the rivers; at Home, today's note
    /// there. So twice tapped, from anywhere, it is today.
    private func goHome() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if homeLit {
            withAnimation(.snappy(duration: 0.28)) { store.open(name: Days.name(Date()), after: river.selected) }
            return
        }
        withAnimation(.snappy(duration: 0.3)) {
            store.goHome()
            state.showsRivers = false
        }
    }

    /// Home, in the bar.
    private var homeButton: some View {
        homeMenu {
            Image(systemName: homeSymbol).contentTransition(.symbolEffect(.replace)).font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48).contentShape(Circle())
        }
        .glassEffect(.regular.interactive(), in: .circle)
    }

    /// Home, tapped; held, another date to go to, and the rivers shown lately.
    private func homeMenu<Face: View>(@ViewBuilder _ face: () -> Face) -> some View {
        Menu {
            Button("Go to Date…", systemImage: "calendar") { showsCalendar = true }
            Divider()
            ForEach(store.recentRivers, id: \.self) { place in
                Button {
                    withAnimation(.snappy(duration: 0.3)) {
                        store.show(place)
                        state.showsRivers = false
                    }
                } label: {
                    let (title, symbol) = recentLabel(place)
                    Label(title, systemImage: symbol)
                }
            }
            if store.recentRivers.isEmpty { Text("No other rivers shown lately") }
        } label: {
            face()
        } primaryAction: {
            goHome()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(homeLit ? "Today" : "Home")
        .accessibilityHint("Hold for another date, or the rivers shown lately")
    }

    /// A recent river's name, and a symbol for it: its icon, or a river's.
    private func recentLabel(_ place: SidebarPlace) -> (String, String) {
        switch place {
        case .saved(let name):
            let info = store.savedRivers.first { $0.name == name }
            let symbol = name == GraphStore.inboxRiver ? "tray" : name == GraphStore.pinnedRiver ? "pin" : info?.icon ?? (info?.isQuery == true ? "line.3.horizontal.decrease.circle" : "water.waves")
            return (name, symbol)
        case .open(let id):
            let river = store.rivers.first { $0.id == id }
            return (river.map { store.title(of: $0) } ?? "River", river?.icon ?? "water.waves")
        }
    }

    /// At the foot: Home, finding, everything else, and a new note.
    private var bar: some View {
        GlassEffectContainer(spacing: 8) {
            if state.tucked {
                // Tucked away while reading down: read up, it is back.
                Color.clear.frame(height: 1)
            } else {
                HStack(spacing: 8) {
                    // Home first, where it never moves: going there makes a way back, whose arrow
                    // would else come under a second tap.
                    if !nameOnly { homeButton.glassEffectID("home", in: glass) }
                    // Back, while there is somewhere to go back to — or forward, gone all the way back.
                    if store.canGoBack || store.canGoForward, !nameOnly { back.transition(.scale.combined(with: .opacity)) }
                    if !nameOnly {
                        Button { state.find() } label: { Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).frame(width: 48, height: 48).contentShape(Circle()) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Find")
                            .glassEffect(.regular.interactive(), in: .circle)
                            .glassEffectID("find", in: glass)
                            .highPriorityGesture(turning)
                    }
                    if !nameOnly { more.frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: .circle).glassEffectID("more", in: glass) }
                    // Between them, room to drag the river aside by: past a third of the way, every river.
                    Color.clear.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                        .highPriorityGesture(turning)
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
                CalendarPopover(store: store, from: store.river.calendarDay) { title in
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

    /// The bar dragged to the right: the river follows the finger, and
    /// past a third of the way slides away to show every river. Dragged
    /// up, the same.
    private var turning: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($turningNow) { _, now, _ in now = true }
            .onChanged { drag in
                // The name is held, and its notes swept over: the river stays where it is.
                guard !wasJumping else { return }
                guard abs(drag.translation.width) >= abs(drag.translation.height) else { return }
                // To the left there is nothing: it gives a little, and no more.
                state.swipe = drag.translation.width > 0 ? drag.translation.width : drag.translation.width / 4
            }
            .onEnded { drag in
                guard !wasJumping else { return }
                if drag.translation.height < -24, abs(drag.translation.height) > abs(drag.translation.width) {
                    withAnimation(.snappy(duration: 0.3)) {
                        state.swipe = 0
                        state.showsRivers = true
                    }
                    return
                }
                PhoneShell.slide(state, drag: drag, width: width)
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
                        Button(store.title(of: place.path, or: place.title), systemImage: store.emblem(path: place.path, title: place.title).symbol ?? "doc.text") {
                            withAnimation(.snappy(duration: 0.28)) { store.goBack(to: place, in: river) }
                        }
                    }
                }
            }
            if !river.all.isEmpty { Button("Overview", systemImage: "square.grid.2x2") { state.showsCards = true } }
            Section {
                Button("Go to Date…", systemImage: "calendar.badge.clock") { showsCalendar = true }
                Button("New Note from Pasteboard", systemImage: "doc.on.clipboard") { store.newNoteFromPasteboard() }
                    .disabled(!UIPasteboard.general.hasStrings && !UIPasteboard.general.hasImages)
                if river.isTimeline {
                    // Its days are neither folded nor closed.
                } else if river.all.contains(where: { !$0.folded }) {
                    Button("Fold All", systemImage: "rectangle.compress.vertical") { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(true) }; store.rememberRivers() }
                } else {
                    Button("Unfold All", systemImage: "rectangle.expand.vertical") { withAnimation(.snappy(duration: 0.3)) { river.setAllFolded(false) }; store.rememberRivers() }
                }
                if !river.isTimeline { Button("Close All Cards", systemImage: "rectangle.stack.badge.minus") { withAnimation(.snappy(duration: 0.28)) { store.closeAll(in: river) } } }
            }
            Menu("River", systemImage: "square.stack") {
                Section {
                    Button("New River", systemImage: "plus") { store.newRiver() }
                    Button(river.name == nil ? "Save River…" : "Rename River…", systemImage: "square.and.arrow.down") {
                        state.name = river.name ?? ""
                        state.naming = river
                    }
                    if let name = river.name {
                        Button("Copy Link to River", systemImage: "link") { UIPasteboard.general.string = "[[rivers/\(name)]]" }
                    }
                    Button("All Rivers", systemImage: "sidebar.left") { withAnimation(.snappy(duration: 0.3)) { state.showsRivers = true } }
                }
                Section {
                    Button("New Query River…", systemImage: "line.3.horizontal.decrease.circle") { store.queryAsk = .new }
                    if !river.isTimeline { Button(river.query == nil ? "Fill from Query…" : "Edit River Query…", systemImage: "slider.horizontal.3") { store.queryAsk = .edit(river) } }
                }
                // Only a river not saved is closed: a saved one is simply left for another.
                if store.unsavedRivers.contains(where: { $0.id == river.id }) {
                    Button("Close River", systemImage: "xmark", role: .destructive) {
                        store.closeRiver(at: store.currentRiver)
                        withAnimation(.snappy(duration: 0.3)) { state.showsRivers = true }
                    }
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
/// A button of the rail, or its pill: paper, with a hairline round it.
private struct RailFace<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    var on = true
    func body(content: Content) -> some View {
        content.background {
            if on { shape.fill(Color.inkPaper).overlay(shape.strokeBorder(Color.inkRule, lineWidth: 1)) }
        }
    }
}

/// The rail's place shown: blue, on a blue wash. The others are as the rail is.
private struct RailLight: ViewModifier {
    let lit: Bool
    func body(content: Content) -> some View {
        if lit { content.foregroundStyle(Color.inkAccent).background(Circle().fill(Color.inkAccent.opacity(0.16))) } else { content }
    }
}

/// A button's own glass, a circle — or none, standing in the rail.
private struct OwnGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.glassEffect(.regular.interactive(), in: .circle) } else { content }
    }
}
#endif
