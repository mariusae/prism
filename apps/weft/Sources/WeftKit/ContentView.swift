#if os(macOS)
import Prism
import PrismEmblem
import SwiftUI

/// What the app's menus, and its keys, ask of the window in front.
@MainActor
@Observable
public final class WindowActions {
    /// Moved to bring Quick Open up; `typed` is what brought it, if a key did.
    public var quickOpen = 0
    public var typed = ""
    public var sidebar = 0
    /// Moved to bring the calendar up.
    public var calendar = 0
    /// Moved to show the river whole, its cards as tiles — or, shown so, the river again.
    public var overview = 0
    /// Moved to show every river at once, each a tile — or, shown so, the river again.
    /// Moved to name the river shown — which saves it.
    public var saveRiver = 0
    /// Moved to find among the river's own notes: by name, or in what they say.
    public init() {}
}

/// A window on a graph: the river, and one bar to go anywhere from.
///
/// The window is the river. There is one bar over it, and one thing in
/// the middle of that bar: where you are, which is also where you go
/// from — a click on it, ⌘O, or simply starting to type, finds a page or
/// names a new one. The sidebar is there for who wants a list beside the
/// river, and out of the way until asked for.
/// Takes the window's own bar's line from under it, and lets the river
/// run up to the window's top: the bar is filled with the page's paper.
/// A tooltip over a view, drawn by AppKit: the area takes no clicks, drags
/// or drops — they go to what is under it — and only says its words when
/// the pointer rests on it.
struct ToolTipArea: NSViewRepresentable {
    let text: String

    final class Area: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Area {
        let view = Area()
        view.toolTip = text
        return view
    }

    func updateNSView(_ view: Area, context: Context) {
        if view.toolTip != text { view.toolTip = text }
    }
}

private struct ClearTitleBar: NSViewRepresentable {
    final class Watcher: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.styleMask.insert(.fullSizeContentView)
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}
}

public struct ContentView: View {
    let store: GraphStore
    let actions: WindowActions
    @State private var showsQuickOpen = false
    @State private var showsCalendar = false
    @State private var seed = ""
    /// Whether the river is shown whole: its cards as tiles.
    @State private var showsOverview = false
    /// Whether the sidebar — the rivers — is put away. Shown unless it was.
    @AppStorage("WeftSidebarHidden") private var sidebarHidden = false
    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(get: { sidebarHidden ? .detailOnly : .all }, set: { sidebarHidden = $0 == .detailOnly })
    }
    /// How wide the river's side of the window is: what the bar is fitted to.
    @State private var detailWidth: CGFloat = 900
    /// What is looked at stands beside the river, to write as one reads, rather than over it.
    @AppStorage(ViewerKeys.besideKey) private var viewsBeside = false
    /// How much of the room it takes there.
    @AppStorage("Viewer.share") private var viewerShare = 0.5
    /// How wide it stands beside the river; nothing, where it is over it, or not there.
    private var viewerWidth: CGFloat {
        guard store.viewing != nil, viewsBeside, detailWidth >= ViewerKeys.roomBeside else { return 0 }
        return min(max(detailWidth * viewerShare, 340), detailWidth - 380).rounded()
    }

    public init(store: GraphStore, actions: WindowActions) {
        self.store = store
        self.actions = actions
    }

    /// What is being moved, as the picker's heading says it.
    private func movingLabel(_ moving: GraphStore.MovingCards) -> String {
        guard moving.ids.count == 1, let card = moving.river.card(moving.ids[0]) else { return "\(moving.ids.count) cards" }
        return "“\(store.title(of: card.path, or: card.title))”"
    }

    public var body: some View {
        #if DEBUG
        let _ = EditorProbe.listen(store: store)
        #endif
        NavigationSplitView(columnVisibility: columns) {
            Sidebar(store: store, onSearch: { show("") })
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 400)
        } detail: {
            HStack(spacing: 0) {
            RiverView(store: store, river: store.river, onQuickOpen: { show("") }, onOverview: { showsOverview = true })
                .id(store.river.id)
                // Pinched together, the river is seen whole; the river itself stays under it, where it was.
                .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification < 0.8 { showsOverview = true } })
                .overlay {
                    if showsOverview {
                        CardsOverview(store: store, river: store.river, isShown: $showsOverview)
                            .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification > 1.25 { showsOverview = false } })
                            .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    }
                }
                .animation(.easeOut(duration: 0.16), value: showsOverview)
                Color.clear.frame(width: viewerWidth)
            }
                // What is looked at: over the river, which stays as it was under it, or beside it.
                // One view either way, so that it stays where it is read to as it goes from one to the other.
                .overlay(alignment: .trailing) {
                    if let viewing = store.viewing {
                        ViewerPanel(store: store, viewing: viewing).id(viewing.id)
                            .frame(width: viewerWidth > 0 ? viewerWidth : nil)
                            .environment(\.viewerHasRoomBeside, detailWidth >= ViewerKeys.roomBeside)
                            .overlay(alignment: .leading) { if viewerWidth > 0 { ViewerDivider(share: $viewerShare, room: detailWidth) } }
                            .transition(.opacity)
                    }
                }
                .onChange(of: viewerWidth, initial: true) { _, width in ViewerKeys.width = width }
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { detailWidth = $0 }
                .overlay(alignment: .top) {
                    if showsQuickOpen {
                        ZStack(alignment: .top) {
                            Color.black.opacity(0.06).ignoresSafeArea().onTapGesture { showsQuickOpen = false }
                            QuickOpen(store: store, isShown: $showsQuickOpen, seed: seed).padding(.top, 6)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                    }
                }
                .animation(.easeOut(duration: 0.12), value: showsQuickOpen)
                // ⇧⌘M: a river to move the card chosen to, found by name.
                .overlay(alignment: .top) {
                    if let moving = store.movingCards {
                        ZStack(alignment: .top) {
                            Color.black.opacity(0.06).ignoresSafeArea().onTapGesture { store.movingCards = nil }
                            RiverPicker(store: store, river: moving.river, what: movingLabel(moving)) { target, copying in
                                store.movingCards = nil
                                store.move(moving.ids, from: moving.river, to: target, copying: copying)
                            } cancel: { store.movingCards = nil }
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.inkPaper))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.inkRule))
                            .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
                            .padding(.horizontal, 24)
                            .padding(.top, 6)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                    }
                }
                .animation(.easeOut(duration: 0.12), value: store.movingCards?.id)
                .overlay(alignment: .bottom) { UndoPill(store: store).padding(.bottom, 16) }
                // Finding in the river: at its top right, as a document's find is.
                .overlay(alignment: .topTrailing) {
                    if store.finding.isShown {
                        FindBar(find: store.finding).padding(.top, 10).padding(.trailing, 34 + viewerWidth)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
                .animation(.easeOut(duration: 0.14), value: store.finding.isShown)
                // The bar's own fill is none: the river paints the page's paper under it (see RiverView).
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .background(ClearTitleBar())
                .toolbar {
                    // Back and forward through where the reader has been: a click a step; right-clicked, the list.
                    ToolbarItemGroup(placement: .navigation) {
                        Button { withAnimation(.snappy(duration: 0.24)) { store.goBack() } } label: { Label("Back", systemImage: "chevron.left") }
                            .disabled(!store.canGoBack)
                            .help("Back (⌘[)")
                            .contextMenu {
                                ForEach(Array(store.backPlaces.reversed().enumerated()), id: \.element.id) { index, place in
                                    Button(store.title(of: place)) { store.goBack(index + 1) }
                                }
                            }
                        Button { withAnimation(.snappy(duration: 0.24)) { store.goForward() } } label: { Label("Forward", systemImage: "chevron.right") }
                            .disabled(!store.canGoForward)
                            .help("Forward (⌘])")
                            .contextMenu {
                                ForEach(Array(store.forwardPlaces.reversed().enumerated()), id: \.element.id) { index, place in
                                    Button(store.title(of: place)) { store.goForward(index + 1) }
                                }
                            }
                        // Home: always somewhere to go back to.
                        Button { withAnimation(.snappy(duration: 0.2)) { store.goHome() } } label: {
                            Label("Home", systemImage: store.river.name == GraphStore.homeRiver ? "house.fill" : "house")
                        }
                        .help("Home (⇧⌘H)")
                    }
                    ToolbarItem(placement: .principal) { RiverTitle(store: store, room: min(max(detailWidth - 420, 220), 860), saves: actions.saveRiver) }
                        // A title, not a button among the bar's: on the page's paper, with no glass of its own.
                        .sharedBackgroundVisibility(.hidden)
                    ToolbarItemGroup(placement: .primaryAction) {
                        if !store.conflicted.isEmpty {
                            Button {
                                for page in store.conflicted { store.open(page: page) }
                            } label: { Label("\(store.conflicted.count) to Review", systemImage: "exclamationmark.triangle") }
                            .tint(.orange)
                        }
                        // Turning while a sync is under way; pressed, it syncs now.
                        // At the sidebar's foot, beside the relay's dot, while the sidebar is shown.
                        if sidebarHidden {
                            Syncing(store: store) { syncing in
                                Button { store.syncNow() } label: {
                                    Label(syncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: syncing)
                                        .foregroundStyle(syncing ? Color.inkAccent : Color.inkSecondary)
                                }
                                .help(syncing ? "Syncing…" : (store.syncNote.map { "\($0) — Sync Now (⌘R)" } ?? "Sync Now (⌘R)"))
                            }
                        }
                        // A month of days, to go to any of them, or to a week; with ⌘ held, straight to today.
                        Button {
                            if NSEvent.modifierFlags.contains(.command) {
                                withAnimation(.snappy(duration: 0.28)) { store.open(name: Days.name(Date()), after: store.river.selected) }
                            } else {
                                showsCalendar = true
                            }
                        } label: {
                            Label("Calendar", systemImage: "calendar")
                        }
                        .help("Go to a date (⇧⌘D) — ⌘-click for today (⌘D)")
                        .popover(isPresented: $showsCalendar, arrowEdge: .bottom) {
                            CalendarPopover(store: store, from: store.river.calendarDay) { title in
                                showsCalendar = false
                                withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: store.river.selected) }
                            }
                        }
                        Button { newPage() } label: { Label("New Note", systemImage: "square.and.pencil") }
                            .help("New Note (⌘N)")
                    }
                }
        }
        .sheet(item: Binding(get: { store.queryAsk }, set: { store.queryAsk = $0 })) { ask in QueryRiverEditor(store: store, ask: ask) }
        .sheet(item: Binding(get: { store.movingRows }, set: { store.movingRows = $0 })) { moving in MoveRowsSheet(store: store, moving: moving) }
        .navigationTitle(store.title(of: store.river))
        .toolbar(removing: .title)

        .foregroundStyle(Color.inkText)
        .tint(Color.inkAccent)
        .onChange(of: showsQuickOpen) { _, shown in
            CardSweeps.isCovered = shown || (store.viewing != nil && viewerWidth == 0)
            // Somewhere else is gone to: what was looked at is done with — unless it stands beside.
            if shown, viewerWidth == 0 { store.viewing = nil }
        }
        .onChange(of: store.viewing != nil && viewerWidth == 0) { _, covered in CardSweeps.isCovered = showsQuickOpen || covered }
        .onChange(of: actions.quickOpen) { _, _ in
            if showsQuickOpen { showsQuickOpen = false } else { show(actions.typed) }
            actions.typed = ""
        }
        .onChange(of: actions.calendar) { _, _ in showsCalendar = true }
        .onChange(of: actions.overview) { _, _ in showsOverview.toggle() }
        .onChange(of: store.currentRiver) { _, _ in
            showsOverview = false
            if viewerWidth == 0 { store.viewing = nil }
            if store.finding.isShown { store.finding.close() }
        }
        .onChange(of: actions.sidebar) { _, _ in
            withAnimation(.snappy(duration: 0.2)) { sidebarHidden.toggle() }
        }
    }

    private func show(_ typed: String) {
        seed = typed
        showsQuickOpen = true
    }

    private func newPage() {
        withAnimation(.snappy(duration: 0.28)) { _ = store.newNote() }
    }
}

/// The bar's middle: the river shown, by its name and emblem — the
/// sidebar is the list of them — and, once a card's title has scrolled
/// up under the bar, that title after it. Clicked, the river's name,
/// icon and colour are chosen.
struct RiverTitle: View {
    let store: GraphStore
    /// How wide the bar may be.
    var room: CGFloat
    /// Moved to name the river shown, which saves it.
    var saves = 0
    @State private var styling = false

    /// How wide a card's title, shown in the bar, may be.
    static let stuckWidth: CGFloat = 260

    /// The card whose title is shown in the bar: the river's current card —
    /// the one chosen — and only while its title has scrolled up under the
    /// bar. Another card's title there would say it was the current one.
    private var shownStuck: Card.ID? {
        let river = store.river
        return river.stuck != nil && river.stuck == river.selected ? river.stuck : nil
    }

    var body: some View {
        let river = store.river
        HStack(spacing: 8) {
            Button { styling = true } label: {
                HStack(spacing: 7) {
                    EmblemView(GraphStore.riverEmblem(name: river.name, title: store.title(of: river), icon: river.icon, color: river.color), size: 18, style: .tile, quiet: Color.inkSecondary)
                    // A river not saved is only passing through: its name in italics.
                    Text(store.title(of: river))
                        .font(.system(size: 13, weight: .semibold))
                        .italic(river.name == nil)
                        .foregroundStyle(river.name == nil ? Color.inkSecondary : Color.inkText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    // It opens: its name, icon and colour.
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.inkSecondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(river.name == nil ? "Name this river to save it, and choose its icon and colour (⌘S)" : "Rename this river, or choose its icon and colour")
            .popover(isPresented: $styling, arrowEdge: .bottom) { RiverLook(store: store, river: river) }
            if let id = shownStuck, let card = river.card(id) {
                Rectangle().fill(Color.inkRule).frame(width: 1, height: 16)
                HStack(spacing: 7) {
                    EmblemView(store.emblem(path: card.path, title: card.title), size: 16, quiet: Color.inkSecondary)
                    Text(store.title(of: card.path, or: card.title))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.inkText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.trailing, 10)
                .frame(maxWidth: Self.stuckWidth, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    river.selected = id
                    river.scrollTarget = (id, (river.scrollTarget?.tick ?? 0) + 1)
                }
                .help("To the top of \(store.title(of: card.path, or: card.title))")
                .transition(.opacity)
                .id(id)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: room)
        .fixedSize()
        .animation(.snappy(duration: 0.22), value: shownStuck)
        .onChange(of: saves) { _, _ in styling = true }
    }
}

/// A river's name, icon and colour, chosen. Naming it saves it.
struct RiverLook: View {
    let store: GraphStore
    let river: River
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                EmblemView(Emblem(title: name.isEmpty ? store.title(of: river) : name, icon: river.icon, color: river.color), size: 24)
                TextField("Name this river to save it", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .onSubmit { store.rename(river, to: name) }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            EmblemPicker(
                title: name.isEmpty ? store.title(of: river) : name,
                icon: Binding(get: { river.icon }, set: { river.icon = $0; keep() }),
                color: Binding(get: { river.color }, set: { river.color = $0; keep() })
            )
        }
        .onAppear { name = river.name ?? "" }
        .onDisappear { store.rename(river, to: name) }
    }

    /// A river given an icon or a colour is saved: called, until named, what it is called now.
    private func keep() {
        if river.name == nil {
            if name.trimmingCharacters(in: .whitespaces).isEmpty { name = store.title(of: river) }
            store.rename(river, to: name)
        }
        store.rememberRivers()
    }
}

#endif
