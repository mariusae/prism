import SwiftUI
import Prism
import PrismEditor
import PrismEmblem
import WeftShared

/// Which cards have their "Linked from" unfolded: by note, on this device.
@MainActor
@Observable
final class MentionFolds {
    static let shared = MentionFolds()
    private static let key = "WeftUnfoldedMentions"

    private(set) var unfolded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])

    func isUnfolded(_ path: String) -> Bool { unfolded.contains(path) }

    func toggle(_ path: String) {
        if unfolded.remove(path) == nil { unfolded.insert(path) }
        UserDefaults.standard.set(Array(unfolded).sorted(), forKey: Self.key)
    }
}

/// "Linked from", unfolded: under a note, each note that links to it — its
/// name, then the rows that do, with what is under them, written in here
/// and so in that note.
struct LinkedExcerpts: View {
    struct Source: Hashable {
        var path: String
        var title: String
        var emblem: Emblem
    }

    let store: GraphStore
    /// The note linked to: the card's.
    let target: String
    let sources: [Source]
    var open: (Int) -> Void
    var follow: (EditorLink) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(sources.enumerated()), id: \.element.path) { index, source in
                VStack(alignment: .leading, spacing: 2) {
                    Button { open(index) } label: {
                        HStack(spacing: 5) {
                            EmblemView(source.emblem, size: 13, style: .plain, quiet: Color.inkSecondary)
                            Text(source.title).fontWeight(.semibold).lineLimit(1)
                        }
                        .font(TextSettings.font(12.5, role: .label))
                        .foregroundStyle(Color.inkSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .pointerStyle(.link)
                    .help("Open \(source.title)")
                    #endif
                    // A river holds a link, and says nothing of it: its name is enough.
                    if GraphStore.riverName(source.path) == nil {
                        LinkedExcerpt(store: store, path: source.path, title: source.title, target: target, follow: follow)
                    }
                }
            }
        }
        .padding(.top, 6)
        #if os(iOS)
        .padding(.leading, 2)
        #endif
    }
}

/// The rows of one note that link to another, as an editor of that note:
/// written in, the note is changed, as in a card of it.
private struct LinkedExcerpt: View {
    let store: GraphStore
    let path: String
    let title: String
    let target: String
    var follow: (EditorLink) -> Void

    @State private var draft: PageDraft
    @State private var card: Card
    @State private var height: CGFloat = 22
    @State private var writing = false

    init(store: GraphStore, path: String, title: String, target: String, follow: @escaping (EditorLink) -> Void) {
        self.store = store
        self.path = path
        self.title = title
        self.target = target
        self.follow = follow
        _draft = State(initialValue: store.draft(path: path, title: title))
        _card = State(initialValue: Card(path: path, title: title, lens: .mentions(target)))
    }

    var body: some View {
        if let shown = draft.view(of: card) {
            HStack(alignment: .top, spacing: 0) {
                // A rule down the left, as a quote is set off: another note's words.
                RoundedRectangle(cornerRadius: 1).fill(Color.inkRule).frame(width: 2).padding(.vertical, 3)
                VStack(alignment: .leading, spacing: 1) {
                    let trail = shown.focusTrail().filter { !$0.isEmpty }
                    if !trail.isEmpty {
                        Text(trail.map(Days.shown).joined(separator: " › ") + " ›")
                            .font(TextSettings.font(11, role: .label))
                            .foregroundStyle(Color.inkFaint)
                            .lineLimit(1)
                    }
                    NoteEditorView(
                        editor: shown, theme: Ink.editorTheme, isWriting: writing, height: $height,
                        refresh: store.linkRevision,
                        pageExists: { name in store.leadsSomewhere(name) },
                        pageArchived: { name in store.resolve(name).map { store.isArchived($0.path) } ?? false },
                        linkLabel: { name in store.linkLabel(name) },
                        linkIcon: { name in store.linkIcon(name) },
                        offers: { found in store.linkOffers(found.typed, this: path) },
                        onChange: { draft.changed(from: card.id) },
                        onFocus: { focused in
                            writing = focused
                            if !focused { draft.saveNow() }
                        },
                        onFollow: follow
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 8)
            }
        }
    }
}
