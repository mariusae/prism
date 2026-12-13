import PrismEditor
import SwiftUI

/// Pictures or a PDF being looked at, over the river: those of one line of
/// a note, and which note — where a passage highlighted is written.
struct Viewing: Identifiable, Equatable {
    let id = UUID()
    var pictures: [EditorPicture]
    /// The note they are in, by its path.
    var note: String
    var title: String
}

#if os(macOS)
import AppKit
import PDFKit

extension GraphStore {
    /// Looks at what a line of a note shows, over the river.
    func look(at pictures: [EditorPicture], in note: String, title: String) {
        withAnimation(.easeOut(duration: 0.16)) { viewing = Viewing(pictures: pictures, note: note, title: title) }
    }
}

/// What the viewer shows and does. Pictures and PDFs are one kind of thing
/// here: a document, a picture a page of it — so that each is zoomed,
/// turned through and scrolled the same way.
@MainActor
@Observable
final class ViewerModel {
    enum State { case loading, ready, failed }

    /// Those shown, one to a window: a window's keys are its own viewer's.
    private static let shown = NSHashTable<ViewerModel>.weakObjects()
    static func shown(in window: NSWindow) -> ViewerModel? { shown.allObjects.first { !$0.isClosed && $0.view.window === window } }
    @ObservationIgnored private var isClosed = false

    let viewing: Viewing
    let store: GraphStore
    @ObservationIgnored let view = ViewerPDFView()
    @ObservationIgnored let thumbnails = PDFThumbnailView()
    private(set) var state = State.loading
    private(set) var count = 0
    private(set) var page = 0
    private(set) var hasSelection = false
    /// Whether its pages are scrolled through, one under another, or turned one at a time.
    private(set) var scrolls = false
    /// Which picture or PDF each page is of.
    @ObservationIgnored private var owners: [EditorPicture] = []
    @ObservationIgnored private var watching: [NSObjectProtocol] = []

    var isFinding = false
    var typed = "" { didSet { if typed != oldValue { find() } } }
    private(set) var found: [PDFSelection] = []
    private(set) var foundAt = 0

    init(viewing: Viewing, store: GraphStore) {
        self.viewing = viewing
        self.store = store
        view.turned = { [weak self] in self?.turn($0) }
        view.minScaleFactor = 0.05
        view.maxScaleFactor = 12
        view.backgroundColor = Ink.page
        view.displaysPageBreaks = true
        thumbnails.pdfView = view
        thumbnails.thumbnailSize = CGSize(width: 84, height: 110)
        thumbnails.backgroundColor = .clear
        Self.shown.add(self)
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pageChanged() } },
            center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let has = self.view.currentSelection?.string?.contains { !$0.isWhitespace } == true
                    if has != self.hasSelection { self.hasSelection = has }
                }
            },
        ]
    }

    func close() {
        watching.forEach { NotificationCenter.default.removeObserver($0) }
        watching = []
        isClosed = true
        withAnimation(.easeOut(duration: 0.14)) { if store.viewing?.id == viewing.id { store.viewing = nil } }
    }

    // MARK: What is shown

    /// The PDF the page shown is of, if it is one with words.
    var paper: EditorPicture? {
        guard owners.indices.contains(page), isPaper else { return nil }
        return owners[page]
    }
    /// Whether what is shown is a PDF, not pictures alone.
    private(set) var isPaper = false
    var picture: EditorPicture? { owners.indices.contains(page) ? owners[page] : viewing.pictures.first }

    func load() async {
        let shown = PDFDocument()
        var whole: PDFDocument?
        for picture in viewing.pictures {
            let (document, image) = await read(picture)
            if let document {
                isPaper = true
                // A PDF alone is shown as it is: its links and its outline its own.
                if viewing.pictures.count == 1 { whole = document }
                for index in 0..<document.pageCount {
                    guard let page = document.page(at: index) else { continue }
                    if whole == nil, let copy = page.copy() as? PDFPage { shown.insert(copy, at: shown.pageCount) }
                    owners.append(picture)
                }
            } else if let image, let page = PicturePage(image: image) {
                page.number = shown.pageCount + 1
                shown.insert(page, at: shown.pageCount)
                owners.append(picture)
            }
        }
        guard !isClosed else { return }
        guard !owners.isEmpty else { state = .failed; return }
        let document = whole ?? shown
        count = document.pageCount
        // A PDF is read down; pictures are turned through — until told otherwise.
        scrolls = UserDefaults.standard.object(forKey: scrollsKey) as? Bool ?? isPaper
        let at = Carousels.shared.index(for: viewing.pictures, of: count)
        view.displayMode = scrolls ? .singlePageContinuous : .singlePage
        view.document = document
        state = .ready
        page = at
        view.fit()
        go(to: at)
        // Once it is laid out, which is after it is first in the window.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.view.fit()
            self.go(to: at)
            self.view.window?.makeFirstResponder(self.view)
        }
        if isPaper { await markPassages() }
    }

    /// A picture, or a PDF: in the graph, or brought from the web.
    private func read(_ picture: EditorPicture) async -> (PDFDocument?, NSImage?) {
        if Papers.isPaper(picture.address), let file = Pictures.file(at: picture.address, in: store) {
            // Its own, not the note's copy: marked here with what is highlighted, and never saved.
            return (PDFDocument(url: file).flatMap { $0.pageCount > 0 ? $0 : nil }, nil)
        }
        if let image = Pictures.image(at: picture.address, in: store) { return (nil, image) }
        guard picture.address.hasPrefix("http"), let url = URL(string: picture.address),
              let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true else { return (nil, nil) }
        if data.prefix(1024).range(of: Data("%PDF".utf8)) != nil, let document = PDFDocument(data: data), document.pageCount > 0 { return (document, nil) }
        return (nil, NSImage(data: data))
    }

    // MARK: Turned, scrolled, zoomed

    private var scrollsKey: String { isPaper ? "Viewer.papersScroll" : "Viewer.picturesScroll" }

    func toggleScrolls() {
        scrolls.toggle()
        UserDefaults.standard.set(scrolls, forKey: scrollsKey)
        let at = page
        view.displayMode = scrolls ? .singlePageContinuous : .singlePage
        view.fit()
        go(to: at)
    }

    func turn(_ step: Int) { go(to: page + step) }

    func go(to index: Int) {
        guard let document = view.document, let to = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        let box = to.bounds(for: .cropBox)
        view.go(to: PDFDestination(page: to, at: NSPoint(x: box.minX, y: box.maxY)))
    }

    private func pageChanged() {
        guard state == .ready, let shown = view.currentPage, let index = view.document?.index(for: shown), index != NSNotFound, index != page else { return }
        page = index
        // The note's own carousel goes along: closed, it is where this was.
        Carousels.shared.set(index, for: viewing.pictures)
    }

    func zoom(by factor: CGFloat) {
        view.isZoomed = true
        view.scaleFactor *= factor
    }

    func zoomToFit() {
        view.isZoomed = false
        view.fit()
    }

    // MARK: Found

    private func find() {
        guard let document = view.document, typed.count > 1 else {
            found = []
            view.highlightedSelections = nil
            return
        }
        found = document.findString(typed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for one in found { one.color = NSColor.systemYellow.withAlphaComponent(0.5) }
        view.highlightedSelections = found
        // From where one is reading, not from the start.
        foundAt = found.firstIndex { $0.pages.first.map { document.index(for: $0) >= page } ?? false } ?? 0
        showFound()
    }

    func step(back: Bool) {
        guard !found.isEmpty else { return NSSound.beep() }
        foundAt = (foundAt + (back ? -1 : 1) + found.count) % found.count
        showFound()
    }

    private func showFound() {
        guard found.indices.contains(foundAt) else { return }
        view.setCurrentSelection(found[foundAt], animate: true)
        view.scrollSelectionToVisible(nil)
    }

    func stopFinding() {
        isFinding = false
        typed = ""
        view.clearSelection()
        view.window?.makeFirstResponder(view)
    }

    // MARK: Highlighted

    /// The words chosen, written into the note under the PDF, and marked here.
    func highlight() {
        guard let paper, let selection = view.currentSelection, let words = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return NSSound.beep() }
        store.highlight(words, of: paper.address, in: viewing.note)
        mark(selection)
        view.clearSelection()
    }

    private func mark(_ selection: PDFSelection) {
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let note = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                note.color = NSColor.systemYellow.withAlphaComponent(0.45)
                page.addAnnotation(note)
            }
        }
    }

    /// The passages the note keeps, marked where they are: each looked for
    /// on each page, its spaces and line breaks all one.
    private func markPassages() async {
        guard let document = view.document else { return }
        for address in Set(owners.map(\.address)) {
            var left = store.highlights(in: viewing.note, of: address).map(PassageText.init).filter { !$0.words.isEmpty }
            guard !left.isEmpty else { continue }
            for index in 0..<document.pageCount where owners.indices.contains(index) && owners[index].address == address {
                guard !left.isEmpty, !isClosed, let page = document.page(at: index), let text = page.string else { continue }
                let read = PassageText(text)
                left.removeAll { passage in
                    guard let range = read.range(of: passage), let selection = page.selection(for: range) else { return false }
                    mark(selection)
                    return true
                }
                await Task.yield()
            }
        }
    }

    // MARK: Keys

    /// A key pressed while it is shown: ahead of the river's, which is under it.
    func pressed(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "w"): close(); return true
        case ([.command], "f"): if isPaper { isFinding = true }; return true
        case ([.command], "g"): step(back: false); return true
        case ([.command, .shift], "g"): step(back: true); return true
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "+"), ([.command, .shift], "="): zoom(by: 1.25); return true
        case ([.command], "-"): zoom(by: 0.8); return true
        case ([.command], "0"): zoomToFit(); return true
        case ([.control, .command], "h"): highlight(); return true
        default: break
        }
        // Not left for the menu, where it deletes the note under this.
        if flags == .command, event.keyCode == 51 { return !(event.window?.firstResponder is NSText) }
        if key == "\u{1B}", flags.isEmpty {
            if isFinding { stopFinding() } else { close() }
            return true
        }
        guard flags.isEmpty, !(event.window?.firstResponder is NSText) else { return false }
        switch event.specialKey {
        case .leftArrow: turn(-1); return true
        case .rightArrow: turn(1); return true
        case .upArrow where !scrolls: turn(-1); return true
        case .downArrow where !scrolls: turn(1); return true
        default: break
        }
        // As in the Finder: what Space opened, Space closes — but a page read down goes on down.
        if key == " ", !scrolls { close(); return true }
        return false
    }
}

/// Words, with every run of spaces and line breaks one space, and where each was: how a passage kept
/// on one line is found on a page that breaks it over several.
struct PassageText {
    let words: String
    /// For each UTF-16 unit of `words`, where it was.
    private let places: [Int]

    init(_ text: String) {
        var units: [UInt16] = [], places: [Int] = []
        var inSpace = true
        for (index, unit) in text.utf16.enumerated() {
            let isSpace = unit == 32 || (9...13).contains(unit) || unit == 0xA0 || unit == 0x2028 || unit == 0x2029
            if isSpace {
                if !inSpace { units.append(32); places.append(index) }
            } else {
                units.append(unit)
                places.append(index)
            }
            inSpace = isSpace
        }
        if units.last == 32 { units.removeLast(); places.removeLast() }
        words = String(decoding: units, as: UTF16.self)
        self.places = places
    }

    /// Where a passage is in the text this was made of.
    func range(of passage: PassageText) -> NSRange? {
        let found = (words as NSString).range(of: passage.words)
        guard found.location != NSNotFound, found.length > 0, places.indices.contains(NSMaxRange(found) - 1) else { return nil }
        let start = places[found.location]
        return NSRange(location: start, length: places[NSMaxRange(found) - 1] - start + 1)
    }
}

/// A picture as a page: numbered by its place among them, where PDFKit calls every one "1".
final class PicturePage: PDFPage {
    var number = 1
    override var label: String? { "\(number)" }
}

/// The document as it is shown: fitted to the window until it is zoomed, and — turned a page at a
/// time — turned by two fingers swept across.
final class ViewerPDFView: PDFView {
    var turned: ((Int) -> Void)?
    var isZoomed = false
    private var sweep: Sweep?
    private var hasTurned = false

    /// The whole page, turned through; scrolled, as wide as there is room, up to a width that is easy to read.
    func fit() {
        guard !isZoomed, let page = currentPage ?? document?.page(at: 0) else { return }
        let size = Papers.size(of: page), fitting = scaleFactorForSizeToFit
        guard size.width > 0, fitting > 0 else { return }
        let most = displayMode == .singlePage ? 2 : 900 / size.width
        let to = min(fitting, most)
        if abs(scaleFactor - to) > 0.001 { scaleFactor = to }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    override func magnify(with event: NSEvent) {
        isZoomed = true
        super.magnify(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard displayMode == .singlePage, !isZoomed, event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        switch event.phase {
        case .began:
            sweep = Sweep()
            hasTurned = false
        case .changed:
            sweep?.add(event.scrollingDeltaX * sign, event.scrollingDeltaY)
            if let sweep, sweep.lean == .across, !hasTurned, abs(sweep.x) > 40 {
                hasTurned = true
                turned?(sweep.x < 0 ? 1 : -1)
            }
        default: break
        }
    }
}

/// Pictures, or a PDF, looked at over the river.
struct ViewerPanel: View {
    let store: GraphStore
    let viewing: Viewing
    /// Made once, when it is first in the window: not each time the river's side is drawn.
    @State private var model: ViewerModel?

    var body: some View {
        ZStack {
            Color.inkPage.ignoresSafeArea()
            if let model { ViewerPages(store: store, model: model) }
        }
        .onAppear { if model == nil { model = ViewerModel(viewing: viewing, store: store) } }
        .onDisappear { model?.close() }
    }
}

private struct ViewerPages: View {
    let store: GraphStore
    @Bindable var model: ViewerModel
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
            Text(model.viewing.title).font(.headline).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
            if model.count > 1 {
                Text("\(model.page + 1) of \(model.count)").font(.callout.monospacedDigit()).foregroundStyle(Color.inkSecondary).fixedSize().padding(.leading, 6)
            }
            Spacer(minLength: 12)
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
            if let picture = model.picture {
                Menu { PictureFileMenu(store: store, picture: picture, copies: !Papers.isPaper(picture.address)) } label: { Image(systemName: "ellipsis").frame(width: 30, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            button("xmark", "Close (Esc)") { model.close() }
        }
        .foregroundStyle(Color.inkSecondary)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var finding: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption)
            TextField("Find", text: $model.typed).textFieldStyle(.plain).frame(width: 150).focused($findFocused).foregroundStyle(Color.inkText)
                .onSubmit { model.step(back: NSEvent.modifierFlags.contains(.shift)); findFocused = true }
            if model.typed.count > 1 { Text(model.found.isEmpty ? "None" : "\(model.foundAt + 1) of \(model.found.count)").font(.caption.monospacedDigit()).fixedSize() }
            Button { model.stopFinding() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.inkHover))
    }

    private func button(_ symbol: String, _ name: String, act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).frame(width: 30, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
    }
}

/// A view kept elsewhere, shown here.
private struct Hosted: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
