#if os(macOS)
import AppKit
import PDFKit
import PrismEditor
import SwiftUI

/// Pictures, or a PDF, looked at over the river.
struct ViewerPanel: View {
    let store: GraphStore
    let viewing: Viewing
    /// Which of what a note has to read is read.
    @State private var index = 0

    var body: some View {
        ZStack {
            Color.inkPage.ignoresSafeArea()
            if viewing.sources.indices.contains(index) {
                let source = viewing.sources[index], steps = ViewerSteps(store: store, viewing: viewing, index: $index)
                if source.isPDF {
                    PaperPanel(store: store, viewing: { var one = viewing; one.pictures = [EditorPicture(address: source.address)]; return one }(), steps: steps).id(source)
                } else {
                    ArticlePanel(store: store, viewing: viewing, source: source, steps: steps).id(source)
                }
            } else if let file = viewing.pictures.first, file.isFile {
                FilePanel(store: store, viewing: viewing, file: file)
            } else {
                PaperPanel(store: store, viewing: viewing, steps: nil)
            }
        }
    }
}

private struct PaperPanel: View {
    let store: GraphStore
    let viewing: Viewing
    let steps: ViewerSteps?
    /// Made once, when it is first in the window: not each time the river's side is drawn.
    @State private var model: ViewerModel?

    var body: some View {
        ZStack { if let model { ViewerPages(store: store, model: model, steps: steps) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { if model == nil { model = ViewerModel(viewing: viewing, store: store) } }
            .onDisappear { model?.retire() }
    }
}

/// Reading a note: to the page before and the next, of several; and, for a
/// note saved to read, done with it or put off — and the next one read.
struct ViewerSteps: View {
    let store: GraphStore
    let viewing: Viewing
    @Binding var index: Int

    var body: some View {
        HStack(spacing: 4) {
            if viewing.sources.count > 1 {
                ViewerButton(symbol: "chevron.left", name: "The Page Before") { index -= 1 }.disabled(index == 0)
                Text("\(index + 1)/\(viewing.sources.count)").font(.caption.monospacedDigit()).fixedSize().help("Which of what this note has to read")
                ViewerButton(symbol: "chevron.right", name: "The Next Page") { index += 1 }.disabled(index >= viewing.sources.count - 1)
            }
            if store.isInInbox(viewing.note) {
                Menu {
                    ForEach(ReadingQueue.Snooze.allCases, id: \.self) { snooze in Button(snooze.title, systemImage: snooze.symbol) { finish(snooze) } }
                } label: { Label("Later", systemImage: "clock").padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Out of the Inbox, to come back another day")
                Button { finish(nil) } label: { Label("Done", systemImage: "checkmark").padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).fixedSize()
                    .help("Out of the Inbox, and on to the next to read")
            }
        }
    }

    private func finish(_ snooze: ReadingQueue.Snooze?) {
        store.finishReading(path: viewing.note, title: viewing.title, snooze: snooze)
        if let next = store.readingQueue().pages.first(where: { $0.path != viewing.note }) {
            store.readPages(of: next.path, title: next.title)
        } else {
            withAnimation(.easeOut(duration: 0.14)) { store.viewing = nil }
        }
    }
}

/// Over the river, or beside it: where there is room for both.
struct ViewerBesideButton: View {
    @AppStorage(ViewerKeys.besideKey) private var beside = false
    @Environment(\.viewerHasRoomBeside) private var hasRoom

    var body: some View {
        if hasRoom {
            ViewerButton(symbol: beside ? "rectangle" : "rectangle.split.2x1", name: beside ? "Show Over the Cards" : "Show Beside the Cards") { beside.toggle() }
        }
    }
}

extension EnvironmentValues {
    @Entry var viewerHasRoomBeside = false
}

/// The line between the river and what is read beside it, dragged to give either more room.
struct ViewerDivider: View {
    @Binding var share: Double
    let room: CGFloat
    @State private var from: Double?

    var body: some View {
        Color.inkRule.frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let start = from ?? share
                            from = start
                            share = min(max(start - drag.translation.width / max(room, 1), 0.25), 0.75)
                        }
                        .onEnded { _ in from = nil })
            }
    }
}

struct ViewerButton: View {
    let symbol: String
    let name: String
    let act: () -> Void

    var body: some View {
        Button(action: act) { Image(systemName: symbol).frame(width: 30, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
    }
}

private struct ViewerPages: View {
    let store: GraphStore
    @Bindable var model: ViewerModel
    let steps: ViewerSteps?
    @FocusState private var findFocused: Bool
    @AppStorage("Viewer.hidesPages") private var hidesPages = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            Color.inkRule.frame(height: 1)
            HStack(spacing: 0) {
                if model.count > 1, !hidesPages {
                    Hosted(view: model.thumbnails).frame(width: 118)
                    Color.inkRule.frame(width: 1)
                }
                ZStack {
                    Hosted(view: model.view).opacity(model.state == .ready ? 1 : 0)
                    switch model.state {
                    case .loading: ProgressView().controlSize(.small)
                    case .failed: failed
                    case .ready: EmptyView()
                    }
                }
            }
        }
        .foregroundStyle(Color.inkText)
        .task { await model.load() }
        .onChange(of: model.isFinding) { _, finding in findFocused = finding }
    }

    private var failed: some View {
        ContentUnavailableView {
            Label("Couldn\u{2019}t Open It Here", systemImage: "doc.questionmark")
        } description: {
            Text(model.viewing.pictures.first?.address ?? "").lineLimit(2)
        } actions: {
            if let address = model.viewing.pictures.first?.address, address.hasPrefix("http"), let url = URL(string: address) {
                Button("Open in Browser") { NSWorkspace.shared.open(url) }
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            if model.count > 1 { button("sidebar.squares.leading", hidesPages ? "Show Pages" : "Hide Pages") { hidesPages.toggle() } }
            Text(model.viewing.title).font(.headline).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle).frame(minWidth: 70, alignment: .leading).padding(.leading, 6)
            if model.count > 1 {
                Text("\(model.page + 1) of \(model.count)").font(.callout.monospacedDigit()).foregroundStyle(Color.inkSecondary).fixedSize().padding(.leading, 6)
            }
            Spacer(minLength: 12)
            if let steps { steps }
            if model.state == .ready {
                if model.isPaper {
                    if model.isFinding { finding } else { button("magnifyingglass", "Find (⌘F)") { model.isFinding = true } }
                    button("highlighter", "Highlight into “\(model.viewing.title)” (⌃⌘H)") { model.highlight() }.disabled(!model.hasSelection)
                }
                if model.count > 1 {
                    button(model.scrolls ? "rectangle.portrait.arrowtriangle.2.outward" : "rectangle.split.1x2", model.scrolls ? "Show One at a Time" : "Scroll Through Them") { model.toggleScrolls() }
                }
                button("minus.magnifyingglass", "Smaller (⌘−)") { model.zoom(by: 0.8) }
                button("plus.magnifyingglass", "Larger (⌘+)") { model.zoom(by: 1.25) }
            }
            if model.canKeep { ViewerButton(symbol: "square.and.arrow.down", name: "Keep in “\(model.viewing.title)”: there with no web, and on every device") { model.keep() }.disabled(model.isKeeping) }
            if let picture = model.picture {
                Menu { PictureFileMenu(store: store, picture: picture, copies: !Papers.isPaper(picture.address)) } label: { Image(systemName: "ellipsis").frame(width: 30, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            ViewerBesideButton()
            button("xmark", "Close (Esc)") { model.close() }
        }
        .foregroundStyle(Color.inkSecondary)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var finding: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption)
            TextField("Find", text: $model.typed).textFieldStyle(.plain).frame(minWidth: 60, maxWidth: 150).focused($findFocused).foregroundStyle(Color.inkText)
                .onSubmit { model.step(back: NSEvent.modifierFlags.contains(.shift)); findFocused = true }
            if model.typed.count > 1 { Text(model.found.isEmpty ? "None" : "\(model.foundAt + 1) of \(model.found.count)").font(.caption.monospacedDigit()).fixedSize() }
            Button { model.stopFinding() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.inkHover))
    }

    private func button(_ symbol: String, _ name: String, act: @escaping () -> Void) -> some View { ViewerButton(symbol: symbol, name: name, act: act) }
}

/// A view kept elsewhere, shown here.
private struct Hosted: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
