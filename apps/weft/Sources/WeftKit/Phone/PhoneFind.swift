#if os(iOS)
import PrismEmblem
import SwiftUI
import UIKit

/// ⌘K on the phone: a box over the river, its field where the thumb is,
/// right over the keyboard, and what it finds above. It finds what ⌘K finds
/// on the Mac, and, before anything is typed, shows what that shows: today,
/// what is pinned and in the Inbox, what was written last.
struct PhoneFind: View {
    let store: GraphStore
    @Binding var isShown: Bool
    @State private var typed = ""
    @State private var sections: [Finder.Section] = []
    /// How tall what is found stands: the box is no taller.
    @State private var tall: CGFloat = 0
    @FocusState private var typing: Bool

    private var isEmpty: Bool { sections.allSatisfy(\.rows.isEmpty) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.3).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ScrollView {
                    Group {
                        if isEmpty {
                            Text("Nothing found").foregroundStyle(Color.inkSecondary).frame(maxWidth: .infinity).padding(.vertical, 24)
                        } else {
                            FoundRows(store: store, sections: sections, marksFirst: !typed.isEmpty, open: go, changed: find)
                        }
                    }
                    .padding(8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                }
                // Each list its own: found anew, read from its top.
                .id(typed)
                .frame(maxHeight: max(tall, 60))
                Color.inkRule.frame(height: 1)
                field
            }
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.inkPaper))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.inkRule))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
            .frame(maxWidth: 620)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .foregroundStyle(Color.inkText)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .onAppear {
            find()
            typing = true
        }
        .onChange(of: typed) { find() }
        .onChange(of: store.indexRevision) { find() }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSecondary)
            TextField("Find a note, or name a new one", text: $typed)
                .focused($typing)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { if let first = sections.first(where: { !$0.rows.isEmpty })?.rows.first, !typed.isEmpty { go(first.open) } else { close() } }
                .onKeyPress(.escape) { close(); return .handled }
            // What was typed is cleared; then the box is closed.
            Button { if typed.isEmpty { close() } else { typed = "" } } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(Color.inkFaint).frame(width: 44, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(typed.isEmpty ? "Close" : "Clear")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(height: 52)
    }

    private func find() { sections = Finder(store: store).sections(for: typed) }

    private func close() {
        typing = false
        withAnimation(.easeOut(duration: 0.16)) { isShown = false }
    }

    private func go(_ open: @escaping @MainActor (GraphStore) -> Void) {
        close()
        withAnimation(.snappy(duration: 0.28)) { open(store) }
    }
}

/// What is found, in its sections, each row gone to at a tap.
struct FoundRows: View {
    let store: GraphStore
    let sections: [Finder.Section]
    /// Whether the first is marked: what Go goes to.
    var marksFirst = false
    var open: (@escaping @MainActor (GraphStore) -> Void) -> Void
    /// A to-do was ticked off: what is found is found again.
    var changed: () -> Void

    var body: some View {
        // Not lazy, and each row known by its place in the whole list: never by what
        // it is of, nor by its place in its section, which two rows may share.
        let first = sections.firstIndex { !$0.rows.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.offset) { at, section in
                let start = sections[..<at].reduce(0) { $0 + $1.rows.count }
                if let title = section.title {
                    Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(Color.inkSecondary)
                        .padding(.horizontal, 8).padding(.top, at == 0 ? 4 : 14).padding(.bottom, 2)
                }
                ForEach(Array(section.rows.enumerated()), id: \.offset) { offset, row in
                    rowView(row, marked: marksFirst && offset == 0 && at == first).id(start + offset)
                }
            }
        }
    }

    private func rowView(_ row: Finder.Row, marked: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let tick = row.tick {
                Button {
                    tick(store)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    changed()
                } label: { Image(systemName: "circle").font(.system(size: 19)).foregroundStyle(Color.inkSecondary).frame(width: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Done")
            }
            Button { open(row.open) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if row.tick == nil {
                        EmblemView(row.emblem ?? Emblem(symbol: row.symbol), size: 24, style: .plain, quiet: Color.inkSecondary)
                            .frame(width: 28)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.emblem?.caption(row.name) ?? row.name).font(.system(size: 17)).lineLimit(row.tick == nil ? 1 : 3)
                        if let snippet = row.snippet { Text(snippet).font(.system(size: 14)).foregroundStyle(Color.inkSecondary).lineLimit(2) }
                    }
                    Spacer(minLength: 8)
                    if !row.detail.isEmpty {
                        Text(row.detail).font(.system(size: 13)).foregroundStyle(Color.inkFaint).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(marked ? Color.inkHover : .clear))
        .contextMenu {
            // Where it is already, rather than opened here: what ⌘↩ does on the Mac.
            if let goTo = row.goTo { Button("Show in Its River", systemImage: "square.stack") { open(goTo) } }
        }
    }
}
#endif
