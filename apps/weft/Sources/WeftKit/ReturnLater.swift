import Foundation
import Prism
import SwiftUI

/// Move to River on a date — what snooze became. The card leaves the river
/// it is in now, and on the day chosen comes back at the head of the river
/// chosen. Kept in the note's frontmatter, so every device brings it back:
///
///     returns: 2026-12-15
///     returns_to: Work
extension GraphStore {
    static let returnsKey = "returns"
    static let returnsToKey = "returns_to"

    /// The rivers a card can be sent to on a date: the saved ones that
    /// hold cards by hand, in the sidebar's order.
    public var returnTargets: [String] { savedRivers.filter { !$0.isQuery }.map(\.name) }

    /// Takes a card out of its river now, to come back to `name` on `day`.
    public func moveOnDate(_ id: Card.ID, from river: River, to name: String, on day: Date) {
        guard let card = river.card(id) else { return }
        let draft = draft(path: card.path, title: card.title)
        draft.setField(Self.returnsKey, values: [Days.name(day)])
        draft.setField(Self.returnsToKey, values: [name])
        draft.saveNow()
        withAnimation(.snappy(duration: 0.24)) { close(id, in: river) }
        note("river", "“\(draft.label)” comes back to \(name) on \(Days.name(day))")
        bringBackDue()
    }

    /// When a note comes back, if it is away: the day, and the river.
    public func returning(_ path: String) -> (day: String, river: String)? {
        let draft = openDraft(path: path)
        let day = draft?.editor.field(key: Self.returnsKey) ?? ((try? engine.fieldValues(key: Self.returnsKey)) ?? [:])[path]
        let river = draft?.editor.field(key: Self.returnsToKey) ?? ((try? engine.fieldValues(key: Self.returnsToKey)) ?? [:])[path]
        guard let day, let river else { return nil }
        return (day.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")), river.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
    }

    /// Brings back every note whose day has come: put at the head of its
    /// river, and its two fields taken out. Asked when the graph opens and
    /// whenever the app comes to the front.
    public func bringBackDue(now: Date = Date()) {
        ensureToday(now: now)
        // As the index has them, and as the notes open here say — newer than the index, just saved.
        var paths = Set(((try? engine.fieldValues(key: Self.returnsKey)) ?? [:]).keys)
        for (path, draft) in drafts where draft.editor.field(key: Self.returnsKey) != nil { paths.insert(path) }
        guard !paths.isEmpty else { return }
        let today = Days.name(now)
        for path in paths.sorted() {
            guard let (day, name) = returning(path), day <= today else { continue }
            let title = ((try? engine.page(path: path)) ?? nil)?.title ?? Prism.linkName(path: path) ?? path
            if let open = rivers.first(where: { $0.name == name }) {
                if !open.cards.contains(where: { $0.path == path && $0.focus == nil }) {
                    open.cards.insert(Card(path: path, title: title), at: 0)
                    save(open)
                }
            } else if var saved = (try? engine.river(name: name)) ?? nil {
                let key = nameKey(name: Prism.linkName(path: path) ?? title)
                if !saved.cards.contains(where: { nameKey(name: $0.title) == key && $0.focus == nil }) {
                    saved.cards.insert(RiverCard(title: Prism.linkName(path: path) ?? title, focus: nil, foldedRows: [], placeRank: nil, placeKey: nil), at: 0)
                    _ = try? engine.saveRiver(name: name, river: saved)
                    noteSaved(name)
                }
            } else {
                continue // The river is gone: the note waits, its fields kept, till there is one.
            }
            let draft = draft(path: path, title: title)
            draft.setField(Self.returnsKey, values: [])
            draft.setField(Self.returnsToKey, values: [])
            draft.saveNow()
            note("river", "“\(draft.label)” is back in \(name)")
        }
        rememberRivers()
    }
}

/// Asks where, and when: a river, and a day — tomorrow, next week, next
/// month, or one picked.
struct ReturnLaterForm: View {
    let store: GraphStore
    let title: String
    var done: (String, Date) -> Void
    var cancel: () -> Void
    @State private var river = ""
    @State private var day = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move “\(title)” to a River on a Date").font(.headline)
            Picker("River", selection: $river) {
                ForEach(store.returnTargets, id: \.self) { Text($0).tag($0) }
            }
            HStack(spacing: 8) {
                quick("Tomorrow", days: 1)
                quick("Next Week", days: 7)
                quick("Next Month", months: 1)
            }
            DatePicker("Day", selection: $day, in: Date()..., displayedComponents: .date)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Move") { done(river, day) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(river.isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 320)
        .onAppear { if river.isEmpty { river = store.returnTargets.first(where: { $0 == GraphStore.inboxRiver }) ?? store.returnTargets.first ?? "" } }
    }

    private func quick(_ label: String, days: Int = 0, months: Int = 0) -> some View {
        Button(label) {
            var parts = DateComponents()
            parts.day = days
            parts.month = months
            day = Calendar.current.date(byAdding: parts, to: Date()) ?? day
        }
        .buttonStyle(.bordered)
    }
}
