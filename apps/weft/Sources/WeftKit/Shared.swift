import Foundation
import Prism
import PrismEmblem
import SwiftUI

/// A day's name, as the graph writes it: 2026-11-10.
enum Days {
    /// What a page is shown as called, given what it is called: a day's
    /// or a week's by its date as it is read — "Nov 12, 2025", "Week 46,
    /// 2026" — and any other as it is. The engine's rule.
    static func shown(_ title: String) -> String { dateTitle(name: title) ?? title }

    static func name(_ date: Date) -> String {
        dayFormat.string(from: date)
    }

    /// The day a day's name is: "2026-12-15", the start of it.
    static func date(_ name: String) -> Date? { dayFormat.date(from: name.trimmingCharacters(in: .whitespaces)) }

    /// Made once: a formatter is slow to make, and a day's name is asked for as cards are drawn.
    private static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    /// Whether the app is being run without a screen, to be pictured or measured.
    static var isHeadless: Bool {
        ProcessInfo.processInfo.environment["WEFT_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["WEFT_BENCH"] != nil
    }
}

/// Lays its children out in rows, wrapping.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in rows.points.enumerated() {
            // No child is wider than the row: one too long for it is cut short, not let out past the edge.
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: ProposedViewSize(width: min(subviews[index].sizeThatFits(.unspecified).width, bounds.width), height: nil))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var (x, y, rowHeight, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + rowHeight)
    }
}

/// Choosing the note that rows taken out of an outline go to: found as it
/// is typed, or one of those written last.
struct MoveRowsSheet: View {
    let store: GraphStore
    let moving: GraphStore.MovingRows
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var pages: [PageInfo] = []
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Move to…").font(.headline)
                Spacer()
                Button("Cancel") {
                    store.movingRows = nil
                    dismiss()
                }
            }
            .padding([.horizontal, .top], 16)
            TextField("Find a note", text: $typed)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .padding(16)
            List(pages, id: \.path) { page in
                Button {
                    store.finishMove(to: page.path)
                    dismiss()
                } label: {
                    HStack {
                        Text(GraphStore.shown(page)).lineLimit(1)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        #if os(macOS)
        .frame(width: 420, height: 460)
        #endif
        .task(id: typed) {
            let asked = typed.trimmingCharacters(in: .whitespaces)
            let found = asked.isEmpty ? ((try? store.engine.runQuery(body: "sort: -modified\nlimit: 30", this: nil).pages) ?? []) : ((try? store.engine.complete(typed: asked, limit: 20)) ?? [])
            pages = found.filter { $0.path != moving.from }
        }
        .onAppear { typing = true }
    }
}

/// How a card goes when it is closed: a puff, and it is gone.
private struct Poof: ViewModifier {
    var gone: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(gone ? 1.06 : 1)
            .blur(radius: gone ? 18 : 0)
            .opacity(gone ? 0 : 1)
    }
}

extension AnyTransition {
    /// In quietly; out in a puff.
    static var poof: AnyTransition {
        .asymmetric(insertion: .opacity, removal: .modifier(active: Poof(gone: true), identity: Poof(gone: false)))
    }
}

/// Says whether a sync is under way — and for a moment after it is
/// done, so that a quick one is still seen to have happened.
struct Syncing<Content: View>: View {
    let store: GraphStore
    @ViewBuilder var content: (Bool) -> Content
    @State private var shown = false
    @State private var began = Date.distantPast
    /// The least time it is shown for.
    private let least = 0.9

    var body: some View {
        content(shown)
            .onChange(of: store.isSyncing, initial: true) { _, syncing in
                if syncing {
                    shown = true
                    began = Date()
                } else if shown {
                    let left = max(0, least - Date().timeIntervalSince(began))
                    Task {
                        try? await Task.sleep(for: .seconds(left))
                        if !store.isSyncing { shown = false }
                    }
                }
            }
    }
}

/// Stamps a note with a day chosen from a calendar: linked to it in its
/// frontmatter, so that the day's page lists it, as Stamp with Today does.
struct DayStamper: View {
    let draft: PageDraft
    var done: () -> Void
    @State private var day = Date()

    var body: some View {
        VStack(spacing: 10) {
            DatePicker("Day", selection: $day, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Text(Days.shown(Days.name(day))).font(.callout).foregroundStyle(Color.inkSecondary)
                Spacer()
                let stamped = draft.isStamped(Days.name(day))
                Button(stamped ? "Stamped" : "Stamp") {
                    draft.stamp(Days.name(day))
                    done()
                }
                .disabled(stamped)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .foregroundStyle(Color.inkText)
    }
}

/// Gives a note a tag: one typed, or one of those the graph already
/// has. The tag is written in the note's frontmatter.
struct TagAdder: View {
    let store: GraphStore
    let draft: PageDraft
    var done: () -> Void
    @State private var typed = ""
    @State private var all: [TagCount] = []
    @FocusState private var isTyping: Bool

    /// The graph's tags the note has not got, that what is typed is in: most used first.
    private var offers: [TagCount] {
        let has = Set(draft.frontTags.map { nameKey(name: $0) })
        let key = nameKey(name: typed.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        return Array(all.filter { !has.contains(nameKey(name: $0.tag)) && (key.isEmpty || nameKey(name: $0.tag).contains(key)) }.prefix(14))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "number").foregroundStyle(Color.inkSecondary)
                field
                Button("Add") { add(typed) }
                    .disabled(typed.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
            if !offers.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(offers, id: \.tag) { offer in
                        Button { add(offer.tag) } label: {
                            Text(offer.tag).font(.callout).lineLimit(1)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .foregroundStyle(Color.inkAccent)
                                .background(Capsule().fill(Color.inkAccent.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .foregroundStyle(Color.inkText)
        .onAppear {
            all = (try? store.engine.tags()) ?? []
            isTyping = true
        }
    }

    @ViewBuilder private var field: some View {
        #if os(iOS)
        TextField("Tag", text: $typed).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
            .focused($isTyping).onSubmit { add(typed) }
        #else
        TextField("Tag", text: $typed).textFieldStyle(.plain).focused($isTyping).onSubmit { add(typed) }
        #endif
    }

    private func add(_ tag: String) {
        guard draft.addTag(tag) else { return done() }
        done()
    }
}


/// Links a note to another — any note, as Stamp links it to a day: the
/// other named in its frontmatter (`related:`), so that each lists the
/// other, and the other's foot says it is linked from this one.
struct NoteLinker: View {
    let store: GraphStore
    let draft: PageDraft
    var done: () -> Void
    @State private var typed = ""
    @State private var offers: [PageInfo] = []
    @State private var chosen = 0
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(Color.inkSecondary)
                field
            }
            if !offers.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(offers.enumerated()), id: \.element.path) { index, page in
                        let linked = draft.isRelated(page.path, in: store)
                        Button { link(page) } label: {
                            HStack(spacing: 8) {
                                EmblemView(store.emblem(page), size: 18, style: .tile, quiet: Color.inkSecondary)
                                Text(page.label).lineLimit(1)
                                Spacer(minLength: 8)
                                if linked { Image(systemName: "checkmark").foregroundStyle(Color.inkSecondary) }
                            }
                            .padding(.horizontal, 8).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(index == chosen ? Color.inkHover : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(linked)
                    }
                }
            }
        }
        .padding(14)
        .foregroundStyle(Color.inkText)
        .onAppear {
            isTyping = true
            find()
        }
        .onChange(of: typed) { _, _ in find() }
    }

    @ViewBuilder private var field: some View {
        #if os(iOS)
        TextField("Link to a note", text: $typed).autocorrectionDisabled().submitLabel(.done)
            .focused($isTyping).onSubmit(choose)
        #else
        TextField("Link to a note", text: $typed).textFieldStyle(.plain).focused($isTyping).onSubmit(choose)
            .onKeyPress(.downArrow) { chosen = min(chosen + 1, max(offers.count - 1, 0)); return .handled }
            .onKeyPress(.upArrow) { chosen = max(chosen - 1, 0); return .handled }
        #endif
    }

    /// The notes named what is typed — else those written in lately — but the note itself.
    private func find() {
        let name = typed.trimmingCharacters(in: .whitespaces)
        let pages = name.isEmpty
            ? ((try? store.engine.runQuery(body: "sort: -modified\nlimit: 9", this: nil).pages) ?? [])
            : ((try? store.engine.complete(typed: name, limit: 9)) ?? [])
        offers = Array(pages.filter { $0.path != draft.path }.prefix(8))
        chosen = 0
    }

    private func choose() {
        if offers.indices.contains(chosen) { link(offers[chosen]) }
    }

    private func link(_ page: PageInfo) {
        draft.relate(Prism.linkName(path: page.path) ?? page.title)
        done()
    }
}

/// A river carried over another's tab, or its tile in the rivers'
/// overview: the rivers put in that order as it passes, as Safari's tabs
/// are. Whatever else is dropped there — a card, on the Mac — is `other`'s.
struct RiverCarry: DropDelegate {
    let target: River.ID
    let store: GraphStore
    @Binding var carried: River.ID?
    var other: ((DropInfo) -> Bool)? = nil

    func validateDrop(info: DropInfo) -> Bool { carried != nil || other != nil }

    func dropEntered(info: DropInfo) {
        guard let carried, carried != target, let place = store.rivers.firstIndex(where: { $0.id == target }) else { return }
        withAnimation(.snappy(duration: 0.22)) { store.moveRiver(carried, to: place) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard carried != nil else { return other?(info) ?? false }
        carried = nil
        store.rememberRivers()
        return true
    }
}
