#if os(iOS)
import Prism
import PrismEditor
import SwiftUI
import UIKit

/// A note's pages read: each address it has — a link note's own first,
/// then every other link and PDF — its words alone, set for reading, or
/// the site itself; where it was read to kept; a passage highlighted
/// written back into the note, under the link, and marked again whenever
/// the page is read. On the phone, over the river.
struct ReaderPanel: View {
    let store: GraphStore
    /// The river it is read over, closed back into; none in Weft Reader,
    /// where the reader is the whole app.
    var river: River?
    /// The note whose pages these are.
    let place: River.Place
    /// Done with, or put off, where there is no river to go on in: the
    /// app's to go on to the next.
    var onFinish: ((ReadingQueue.Snooze?) -> Void)?
    /// The page as it is read, kept by what shows the panel — so that the
    /// panel, moved to fill the window and back, goes on where it was.
    var shared: ReaderWeb?
    /// Whether it fills the window, where it is read beside a river or a
    /// note; nil, where it fills it anyway.
    var expanded: Binding<Bool>?
    @State private var own: ReaderWeb?
    /// The PDF read, when that is what is: its pages the app's own to show, so that its words can be highlighted.
    @State private var paper: ViewerModel?

    private var web: ReaderWeb { shared ?? own ?? ReaderWeb.placeholder }
    private var index: Int {
        get { web.index }
        nonmutating set { web.index = newValue }
    }
    private var reading: Bool { web.reading ?? true }

    private var sources: [ReaderSource] {
        _ = store.indexRevision
        return store.sources(path: place.path)
    }

    private var label: String { store.title(of: place.path, or: place.title) }
    private var inInbox: Bool { store.isInInbox(place.path) }

    var body: some View {
        let sources = sources
        let source = sources.indices.contains(index) ? sources[index] : nil
        VStack(spacing: 0) {
            bar(sources, source)
            Divider()
            if let source, source.isPDF {
                ZStack {
                    if let paper { PaperPages(model: paper).id(ObjectIdentifier(paper)) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: .bottom)
                .task(id: source.address) {
                    guard paper?.viewing.pictures.first?.address != source.address else { return }
                    web.title = nil
                    paper?.retire()
                    paper = ViewerModel(viewing: Viewing(pictures: [EditorPicture(address: source.address)], note: place.path, title: label), store: store)
                }
                .overlay(alignment: .bottom) { if inInbox { queueBar(overPaper: true) } }
            } else if let source {
                ReaderWebView(web: web)
                    .id(ObjectIdentifier(web))
                    .ignoresSafeArea(edges: .bottom)
                    .task(id: "\(ObjectIdentifier(web).hashValue) \(source.url) \(reading) \(TextSettings.size) \(TextSettings.face.rawValue)") {
                        web.show(source, reading: reading, marks: store.highlights(in: place.path, of: source.address), root: store.root)
                    }
                    .overlay(alignment: .bottom) { if inInbox { queueBar(overPaper: false) } }
                    .overlay {
                        if web.isFetching {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text("Reading the page…").font(.footnote).foregroundStyle(Color.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.inkCard)
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: web.isFetching)
            } else {
                ContentUnavailableView("Nothing to Read", systemImage: "doc.richtext", description: Text("\u{201C}\(label)\u{201D} links to no page."))
                    .frame(maxHeight: .infinity)
            }
        }
        .background(Color.inkCard)
        .foregroundStyle(Color.inkText)
        .onAppear {
            if shared == nil, own == nil { own = ReaderWeb() }
            if web.reading == nil { web.reading = sources.first.map { ReaderPlace.reads($0.url) } ?? true }
        }
    }

    private func bar(_ sources: [ReaderSource], _ source: ReaderSource?) -> some View {
        HStack(spacing: 14) {
            if let river {
                Button { river.reading = nil } label: { Image(systemName: "xmark").frame(minWidth: 28, minHeight: 32).contentShape(Rectangle()) }
                    .accessibilityLabel("Close the Reader")
            }
            if sources.count > 1 {
                Button { index = max(0, index - 1) } label: { Image(systemName: "chevron.left").frame(minWidth: 24, minHeight: 32).contentShape(Rectangle()) }
                    .disabled(index == 0)
                    .accessibilityLabel("The page before")
                Button { index = min(sources.count - 1, index + 1) } label: { Image(systemName: "chevron.right").frame(minWidth: 24, minHeight: 32).contentShape(Rectangle()) }
                    .disabled(index >= sources.count - 1)
                    .accessibilityLabel("The next page")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(web.title ?? source?.name ?? label)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.inkText)
                    .lineLimit(1)
                if let source {
                    Text(source.isPDF && (paper?.count ?? 0) > 1 ? "\((paper?.page ?? 0) + 1) of \(paper?.count ?? 0)" : source.url.host() ?? source.name)
                        .font(.caption)
                        .foregroundStyle(Color.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let source {
                Button { highlight(source) } label: { Image(systemName: "highlighter").frame(minWidth: 28, minHeight: 32).contentShape(Rectangle()) }
                    .accessibilityLabel("Highlight the words chosen, into \u{201C}\(label)\u{201D}")
                if !source.isPDF {
                    Button {
                        web.reading = !reading
                        ReaderPlace.setReads(reading, for: source.url)
                    } label: { Image(systemName: reading ? "doc.plaintext.fill" : "doc.plaintext").frame(minWidth: 28, minHeight: 32).contentShape(Rectangle()) }
                        .accessibilityLabel(reading ? "Show the Site" : "Show Its Words Alone")
                }
                if source.isPDF, let paper, paper.canKeep {
                    Button { paper.keep() } label: { Image(systemName: "square.and.arrow.down").frame(minWidth: 28, minHeight: 32).contentShape(Rectangle()) }
                        .disabled(paper.isKeeping)
                        .accessibilityLabel("Keep in \u{201C}\(label)\u{201D}")
                }
                if source.isOnline {
                    Link(destination: source.url) { Image(systemName: "safari").frame(minWidth: 28, minHeight: 32).contentShape(Rectangle()) }
                        .accessibilityLabel("Open in the Browser")
                }
            }
            if let expanded {
                Button { withAnimation(.snappy(duration: 0.3)) { expanded.wrappedValue.toggle() } } label: {
                    Image(systemName: expanded.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 28, minHeight: 32).contentShape(Rectangle())
                }
                .accessibilityLabel(expanded.wrappedValue ? "Read Beside" : "Fill the Window")
            }
        }
        .font(.system(size: 17))
        .buttonStyle(.plain)
        .foregroundStyle(Color.inkAccent)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// A note saved to read: done with it, or put off — and the next in
    /// the queue read, if there is one.
    /// Over a PDF's page, white whatever the app is, it has a ground of its own: glass there hides its words.
    private func queueBar(overPaper: Bool) -> some View {
        HStack(spacing: 18) {
            Menu {
                ForEach(ReadingQueue.Snooze.allCases, id: \.self) { snooze in
                    Button(snooze.title, systemImage: snooze.symbol) { finish(snooze) }
                }
            } label: {
                Label("Later", systemImage: "clock")
            }
            Divider().frame(height: 18)
            Button { finish(nil) } label: { Label("Done", systemImage: "checkmark") }
        }
        .font(.callout.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(Color.inkAccent)
        // Its words whole, whatever the pane it is in proposes.
        .fixedSize()
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background { if overPaper { Capsule().fill(Color.inkPaper).shadow(color: .black.opacity(0.25), radius: 8, y: 2) } }
        .glassEffect(overPaper ? .identity : .regular.interactive(), in: .capsule)
        .padding(.bottom, 18)
    }

    private func finish(_ snooze: ReadingQueue.Snooze?) {
        guard let river else { return onFinish?(snooze) ?? () }
        store.finishReading(path: place.path, title: place.title, snooze: snooze)
        if let next = store.readingQueue().pages.first(where: { $0.path != place.path }) {
            store.show(path: next.path, title: next.title, in: river)
            river.reading = River.Place(path: next.path, title: next.title)
        } else {
            river.reading = nil
        }
    }

    /// The words chosen, marked in the page and written into the note.
    private func highlight(_ source: ReaderSource) {
        if source.isPDF {
            paper?.highlight()
            return
        }
        web.highlight { passage in
            guard !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            store.highlight(passage, of: source.address, in: place.path)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}
#endif
