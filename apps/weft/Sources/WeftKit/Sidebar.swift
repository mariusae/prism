#if os(macOS)
import Prism
import PrismEmblem
import SwiftUI
import UniformTypeIdentifiers

/// The sidebar: the list of rivers, and the one place they are listed —
/// there are no tabs. Search (⌘K) at its head; then Today, Inbox and
/// Pinned; then the rivers open and not saved yet; then the rivers saved,
/// each with its icon and colour and how many cards it has, in the order
/// they are dragged into — kept in their files, so the same on every
/// device. What is browsed — recent notes, tags, tasks — is in ⌘K.
struct Sidebar: View {
    let store: GraphStore
    /// Asked to bring up ⌘K.
    var onSearch: () -> Void
    /// The row whose river's name, icon and colour are being chosen.
    @State private var styling: SidebarPlace?
    @State private var hovered: SidebarPlace?
    /// The row a card is carried over.
    @State private var targeted: SidebarPlace?
    /// The river a river being dragged would go before, while it is over it.
    @State private var riverTarget: String?

    private var others: [SavedRiverInfo] { store.otherSavedRivers }

    var body: some View {
        VStack(spacing: 0) {
            searchPill
            List {
                if let home = store.savedRivers.first(where: { $0.name == GraphStore.homeRiver }) { riverRow(home) }
                row("Today", Emblem(symbol: "sun.max"), isShown: false) { today() }
                ForEach(GraphStore.firstRivers.dropFirst(), id: \.self) { name in
                    if let saved = store.savedRivers.first(where: { $0.name == name }) { riverRow(saved) }
                }
                if !store.unsavedRivers.isEmpty {
                    Section("Open") {
                        ForEach(store.unsavedRivers) { river in openRow(river) }
                    }
                }
                if !others.isEmpty {
                    Section("Rivers") {
                        ForEach(others) { saved in riverRow(saved) }
                        // Dropped under the last: at the end.
                        Color.clear.frame(height: 10)
                            .overlay(alignment: .top) { if riverTarget == "" { insertion } }
                            .onDrop(of: [UTType.weftRiver], isTargeted: Binding(get: { riverTarget == "" }, set: { riverTarget = $0 ? "" : (riverTarget == "" ? nil : riverTarget) })) { providers in
                                dropRiver(providers, before: nil)
                            }
                    }
                } else {
                    Text("Name a river — click its name at the top, or ⌘S — and it is kept here, on every device.")
                        .font(.callout).foregroundStyle(Color.inkSecondary)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            foot
        }
        .environment(\.defaultMinListRowHeight, 28)
        .background(Color.inkPaper)
    }

    /// ⌘K, as a pill: what search was here, it is there.
    private var searchPill: some View {
        Button(action: onSearch) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Search").foregroundStyle(.secondary)
                Spacer()
                Text("⌘K").font(.caption).foregroundStyle(Color.inkFaint)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .help("Find a note, or do anything (⌘K)")
    }

    /// A saved river: clicked, shown. Its icon on a tile of its colour; a
    /// card carried onto it is moved there (with ⌥, shown in both).
    private func riverRow(_ saved: SavedRiverInfo) -> some View {
        let place = SidebarPlace.saved(saved.name)
        let symbol = saved.name == GraphStore.homeRiver ? "house" : saved.name == GraphStore.inboxRiver ? "tray" : saved.name == GraphStore.pinnedRiver ? "pin" : nil
        let emblem = saved.icon == nil && symbol != nil ? Emblem(symbol: symbol!, color: EmblemColor(named: saved.color)) : saved.emblem
        let number = store.numberedRivers.firstIndex(of: saved.name).flatMap { index -> String? in
            let count = store.numberedRivers.count
            return index < 8 ? "\(index + 1)" : index == count - 1 ? "9" : nil
        }
        let detail = CommandKey.shared.isHeld ? number.map { "⌘\($0)" } : (saved.cards > 0 ? "\(saved.cards)" : nil)
        return row(saved.name, emblem, detail: detail, isShown: store.shownPlace == place, place: place) {
            withAnimation(.snappy(duration: 0.2)) { store.openSaved(saved.name) }
        }
        // A river dragged by its row, to be put before another.
        .onDrag {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.weftRiver.identifier, visibility: .ownProcess) { done in
                done(Data(saved.name.utf8), nil)
                return nil
            }
            return provider
        }
        // A card carried here (moved into this river), or a river (put before this one): one drop, told apart.
        .onDrop(of: [CardMove.type, UTType.weftRiver], delegate: RowDrop(
            entered: { isRiver in
                if isRiver { if !GraphStore.firstRivers.contains(saved.name) { riverTarget = saved.name } } else { targeted = place }
            },
            exited: {
                if riverTarget == saved.name { riverTarget = nil }
                if targeted == place { targeted = nil }
            },
            perform: { providers, isRiver in
                if isRiver { return GraphStore.firstRivers.contains(saved.name) ? false : dropRiver(providers, before: saved.name) }
                targeted = nil
                return saved.isQuery ? false : carry(providers, to: .saved(saved.name))
            }))
        .overlay(alignment: .top) { if riverTarget == saved.name { insertion.offset(y: -3) } }
        .contextMenu {
            Button("Rename…", systemImage: "character.cursor.ibeam") { style(place) }
            Button("Icon and Colour…", systemImage: "paintpalette") { style(place) }
            Button(saved.isQuery ? "Edit River Query…" : "Fill from a Query…", systemImage: "slider.horizontal.3") {
                store.openSaved(saved.name)
                store.queryAsk = .edit(store.river)
            }
            if !GraphStore.firstRivers.contains(saved.name) {
                Divider()
                Button("Move Up", systemImage: "arrow.up") { withAnimation(.snappy(duration: 0.2)) { store.moveSavedRiver(saved.name, by: -1) } }
                Button("Move Down", systemImage: "arrow.down") { withAnimation(.snappy(duration: 0.2)) { store.moveSavedRiver(saved.name, by: 1) } }
            }
            Divider()
            Button("Delete River", systemImage: "trash", role: .destructive) { store.deleteSaved(saved.name) }
        }
    }

    /// A river open and not saved: its name in italics, as a thing in passing is; closed from its row.
    private func openRow(_ river: River) -> some View {
        let place = SidebarPlace.open(river.id)
        return row(store.title(of: river), river.emblem, isShown: store.shownPlace == place, italic: true, place: place) {
            withAnimation(.snappy(duration: 0.2)) { store.show(place) }
        }
        .overlay(alignment: .trailing) {
            if hovered == place {
                Button { close(river) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.inkSecondary)
                        .frame(width: 18, height: 18).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close River (⇧⌘W)")
            }
        }
        .onDrop(of: [CardMove.type], isTargeted: targetBinding(place)) { providers in
            river.query == nil && river.id != store.river.id ? carry(providers, to: .open(river.id)) : false
        }
        .contextMenu {
            Button("Name and Save…", systemImage: "character.cursor.ibeam") { style(place) }
            Button("Icon and Colour…", systemImage: "paintpalette") { style(place) }
            Button(river.query == nil ? "Fill from a Query…" : "Edit River Query…", systemImage: "slider.horizontal.3") { store.queryAsk = .edit(river) }
            Divider()
            Button("Close River", systemImage: "xmark") { close(river) }
        }
    }

    /// Where a river dragged will go: a line between rows.
    private var insertion: some View {
        Capsule().fill(Color.inkAccent).frame(height: 2).padding(.horizontal, 10).allowsHitTesting(false)
    }

    /// A river dropped before another — or, with none, at the end.
    private func dropRiver(_ providers: [NSItemProvider], before target: String?) -> Bool {
        riverTarget = nil
        guard let provider = providers.first else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.weftRiver.identifier) { data, _ in
            guard let data else { return }
            let name = String(decoding: data, as: UTF8.self)
            Task { @MainActor in withAnimation(.snappy(duration: 0.22)) { store.moveSavedRiver(name, before: target) } }
        }
        return true
    }

    private func close(_ river: River) {
        guard let index = store.rivers.firstIndex(where: { $0.id == river.id }) else { return }
        withAnimation(.snappy(duration: 0.2)) { store.closeRiver(at: index) }
    }

    /// The river shown at that place, and its name, icon and colour asked for beside its row.
    private func style(_ place: SidebarPlace) {
        store.show(place)
        styling = place
    }

    private func targetBinding(_ place: SidebarPlace) -> Binding<Bool> {
        Binding(get: { targeted == place }, set: { targeted = $0 ? place : (targeted == place ? nil : targeted) })
    }

    /// A card carried from the river shown, moved to another — or, with ⌥ held, shown in both.
    private func carry(_ providers: [NSItemProvider], to target: RiverTarget) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: CardMove.type.identifier) { data, _ in
            guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            Task { @MainActor in
                let copying = NSEvent.modifierFlags.contains(.option)
                withAnimation(.snappy(duration: 0.24)) { store.move([id], from: store.river, to: target, copying: copying) }
            }
        }
        return true
    }

    private func row(_ title: String, _ emblem: Emblem, detail: String? = nil, isShown: Bool, italic: Bool = false, place: SidebarPlace? = nil, action: @escaping () -> Void) -> some View {
        // Not a button: a button in the list takes the mouse down, and a row could never be dragged.
        HStack(spacing: 8) {
            EmblemView(emblem, size: 20, style: .tile, quiet: isShown ? Color.inkAccent : Color.inkSecondary)
            Text(title).lineLimit(1).fontWeight(isShown ? .semibold : .regular).italic(italic)
                .foregroundStyle(italic && !isShown ? Color.inkSecondary : Color.inkText)
            Spacer(minLength: 0)
            if let detail { Text(detail).font(.caption).monospacedDigit().foregroundStyle(Color.inkSecondary) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
        .onHover { inside in if let place { hovered = inside ? place : (hovered == place ? nil : hovered) } }
        .listRowBackground(
            (isShown || (place != nil && targeted == place))
                ? RoundedRectangle(cornerRadius: 6).fill(Color.inkAccent.opacity(targeted == place && place != nil ? 0.22 : 0.12)).padding(.horizontal, 8)
                : nil)
        .popover(isPresented: Binding(get: { place != nil && styling == place }, set: { if !$0 { styling = nil } }), arrowEdge: .trailing) {
            RiverLook(store: store, river: store.river)
        }
    }

    private func today() {
        withAnimation(.snappy(duration: 0.28)) { store.open(name: QuickOpen.day(Date()), after: store.river.selected) }
    }

    private var foot: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack {
                Text("\(store.root.lastPathComponent) · \(store.pageCount) notes").font(.caption).foregroundStyle(Color.inkSecondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if Account.shared.isAvailable, !Account.shared.isSignedIn || store.needsSignIn {
                    Button(Account.shared.isBusy ? "Signing In…" : "Sign In") { Account.shared.signIn { NotificationCenter.default.post(name: .weftSignedIn, object: nil) } }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.inkAccent)
                        .disabled(Account.shared.isBusy)
                        .help(Account.shared.failure ?? "Sign in to GitHub, to sync this graph")
                }
                // Whether other devices' writing comes in as it is pushed.
                switch store.relay {
                case .off: EmptyView()
                case .connecting: Circle().fill(Color.inkFaint).frame(width: 6, height: 6).help("Reaching the relay…")
                case .listening: Circle().fill(.green.opacity(0.8)).frame(width: 6, height: 6).help("Live: other devices' changes come in as they are made")
                case .waiting(let reason): Circle().fill(.orange.opacity(0.8)).frame(width: 6, height: 6).help("Not live just now (\(reason)); trying again. Changes still come in at each sync.")
                }
                Button { store.syncNow() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .rotationEffect(.degrees(store.isSyncing ? 360 : 0))
                        .animation(store.isSyncing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: store.isSyncing)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.inkSecondary)
                .help(store.syncNote ?? "Sync Now")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }
}

extension Notification.Name {
    /// The account was just signed in to: the graph is to be opened again as it.
    static let weftSignedIn = Notification.Name("WeftSignedIn")
}

/// A drop on a sidebar row, which may be a card or a river: each its own way.
private struct RowDrop: DropDelegate {
    var entered: (_ isRiver: Bool) -> Void
    var exited: () -> Void
    var perform: (_ providers: [NSItemProvider], _ isRiver: Bool) -> Bool

    private static func isRiver(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [UTType.weftRiver]) }

    func dropEntered(info: DropInfo) { entered(Self.isRiver(info)) }
    func dropExited(info: DropInfo) { exited() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        let isRiver = Self.isRiver(info)
        exited()
        return perform(info.itemProviders(for: isRiver ? [UTType.weftRiver] : [CardMove.type]), isRiver)
    }
}
#endif
