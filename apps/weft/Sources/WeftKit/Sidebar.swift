#if os(macOS)
import Prism
import PrismEmblem
import SwiftUI

/// The sidebar: the list of rivers. Search (⌘K) at its head; then Today,
/// Inbox and Pinned; then the rivers saved, each with how many cards it
/// has, in the order they are dragged into — kept in their files, so the
/// same on every device. What is browsed — recent notes, tags, tasks — is
/// in ⌘K, not here.
struct Sidebar: View {
    let store: GraphStore
    /// Asked to bring up ⌘K.
    var onSearch: () -> Void

    private static let first = [GraphStore.inboxRiver, GraphStore.pinnedRiver]

    private var others: [SavedRiverInfo] { store.savedRivers.filter { !Self.first.contains($0.name) } }

    var body: some View {
        VStack(spacing: 0) {
            searchPill
            List {
                row("Today", Emblem(symbol: "sun.max"), isShown: false) { today() }
                ForEach(Self.first, id: \.self) { name in
                    if let saved = store.savedRivers.first(where: { $0.name == name }) { riverRow(saved) }
                }
                if !others.isEmpty {
                    Section("Rivers") {
                        ForEach(others) { saved in riverRow(saved) }
                            .onMove { from, to in
                                var names = others.map(\.name)
                                names.move(fromOffsets: from, toOffset: to)
                                store.orderSavedRivers(names)
                            }
                    }
                } else {
                    Text("Name a river — click its tab’s emblem — and it is kept here, on every device.")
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

    /// A saved river: clicked, gone to in its tab, or opened in a new one.
    private func riverRow(_ saved: SavedRiverInfo) -> some View {
        let symbol = saved.name == GraphStore.inboxRiver ? "tray" : saved.name == GraphStore.pinnedRiver ? "pin" : nil
        let emblem = saved.icon == nil && symbol != nil ? Emblem(symbol: symbol!) : saved.emblem
        return row(saved.name, emblem, detail: saved.cards > 0 ? "\(saved.cards)" : nil, isShown: store.river.name == saved.name) {
            withAnimation(.snappy(duration: 0.2)) { store.openSaved(saved.name) }
        }
        .contextMenu { Button("Delete River", systemImage: "trash", role: .destructive) { store.deleteSaved(saved.name) } }
    }

    private func row(_ title: String, _ emblem: Emblem, detail: String? = nil, isShown: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                EmblemView(emblem, size: 18, quiet: isShown ? Color.inkAccent : Color.inkSecondary)
                Text(title).lineLimit(1).fontWeight(isShown ? .semibold : .regular)
                Spacer(minLength: 0)
                if let detail { Text(detail).font(.caption).monospacedDigit().foregroundStyle(Color.inkSecondary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isShown ? RoundedRectangle(cornerRadius: 6).fill(Color.inkAccent.opacity(0.12)).padding(.horizontal, 8) : nil)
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
#endif
