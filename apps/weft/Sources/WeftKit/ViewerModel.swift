import CryptoKit
import PDFKit
import Prism
import PrismEditor
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What is being looked at, over the river: the pictures or the PDF of one
/// line of a note — or everything a note has to read, its pages on the web
/// and its PDFs — and which note, where a passage highlighted is written.
struct Viewing: Identifiable, Equatable {
    let id = UUID()
    var pictures: [EditorPicture]
    /// The note they are in, by its path.
    var note: String
    var title: String
    /// All there is to read, one at a time; none, for a line of pictures.
    var sources: [ReaderSource] = []
    /// What to be turned to, and marked: the words it was found by.
    var finding: String?
}

extension GraphStore {
    /// Reads what a note has to read — its pages, its PDFs — over the river.
    func readPages(of note: String, title: String) {
        let sources = sources(path: note)
        guard !sources.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.16)) { viewing = Viewing(pictures: [], note: note, title: title, sources: sources) }
    }

    /// Looks at what a line of a note shows, over the river.
    func look(at pictures: [EditorPicture], in note: String, title: String, finding: String? = nil) {
        withAnimation(.easeOut(duration: 0.16)) { viewing = Viewing(pictures: pictures, note: note, title: title, finding: finding) }
    }

    /// A PDF found by what it says: its note shown, and it, over the river, where it says it.
    func look(atPaper hit: SearchHit, finding typed: String) {
        guard let asset = hit.asset else { return }
        show(path: hit.path, title: hit.title, after: river.selected)
        rememberRivers()
        // Once what it was found in has gone, which closes what is looked at.
        DispatchQueue.main.async { self.look(at: [EditorPicture(address: asset)], in: hit.path, title: hit.title, finding: typed) }
    }
}

extension Papers {
    nonisolated static func isPaper(_ data: Data) -> Bool { data.prefix(1024).range(of: Data("%PDF".utf8)) != nil }

    /// A file on the web, brought once and kept on this device: read again with no web at all.
    nonisolated static func fetched(_ url: URL) async -> Data? {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Weft/Papers", isDirectory: true)
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent(name)
        if let kept = try? Data(contentsOf: file) { return kept }
        guard let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true else { return nil }
        if isPaper(data) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return data
    }
}

/// What the viewer shows and does. Pictures and PDFs are one kind of thing
/// here: a document, a picture a page of it — so that each is zoomed,
/// turned through and scrolled the same way.
@MainActor
@Observable
final class ViewerModel {
    enum State { case loading, ready, failed }

    @ObservationIgnored private(set) var isClosed = false

    let viewing: Viewing
    let store: GraphStore
    @ObservationIgnored let view = ViewerPDFView()
    #if os(macOS)
    @ObservationIgnored let thumbnails = PDFThumbnailView()
    #endif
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
        #if os(macOS)
        view.turned = { [weak self] in self?.turn($0) }
        view.minScaleFactor = 0.05
        view.maxScaleFactor = 12
        thumbnails.pdfView = view
        thumbnails.thumbnailSize = CGSize(width: 84, height: 110)
        thumbnails.backgroundColor = .clear
        ViewerKeys.add(self)
        #endif
        view.backgroundColor = Ink.page
        view.displaysPageBreaks = true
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
        retire()
        withAnimation(.easeOut(duration: 0.14)) { if store.viewing?.id == viewing.id { store.viewing = nil } }
    }

    /// No longer shown: something else is, or nothing.
    func retire() {
        watching.forEach { NotificationCenter.default.removeObserver($0) }
        watching = []
        isClosed = true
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
        let sought = viewing.finding.flatMap { Self.page(saying: $0, in: document) }
        let at = sought?.page ?? Carousels.shared.index(for: viewing.pictures, of: count)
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
            self.takeKeys()
            if let sought {
                // Where it is said, marked; and as it was typed, if it is said so: to go on from.
                for one in sought.marks { one.color = PlatformColor.systemYellow.withAlphaComponent(0.5) }
                self.view.highlightedSelections = sought.marks
                if let first = sought.marks.first { self.view.go(to: first) }
            }
        }
        if isPaper { await markPassages() }
    }

    /// A picture, or a PDF: in the graph, or brought from the web.
    private func read(_ picture: EditorPicture) async -> (PDFDocument?, PlatformImage?) {
        if Papers.isPaper(picture.address), let file = Pictures.file(at: picture.address, in: store) {
            // Its own, not the note's copy: marked here with what is highlighted, and never saved.
            return (PDFDocument(url: file).flatMap { $0.pageCount > 0 ? $0 : nil }, nil)
        }
        if let image = Pictures.image(at: picture.address, in: store) { return (nil, image) }
        guard picture.address.hasPrefix("http"), let url = URL(string: picture.address), let data = await Papers.fetched(url) else { return (nil, nil) }
        if Papers.isPaper(data), let document = PDFDocument(data: data), document.pageCount > 0 { return (document, nil) }
        return (nil, PlatformImage(data: data))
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
        #if os(macOS)
        let box = to.bounds(for: .cropBox)
        view.go(to: PDFDestination(page: to, at: CGPoint(x: box.minX, y: box.maxY)))
        #else
        view.go(to: to)
        #endif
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

    /// The page that says what was typed, or the most of its words, and where on it: `nil`, when none says any.
    static func page(saying typed: String, in document: PDFDocument) -> (page: Int, marks: [PDFSelection])? {
        let whole = PassageText(typed).words
        if !whole.isEmpty {
            let found = document.findString(whole, withOptions: [.caseInsensitive, .diacriticInsensitive])
            if let first = found.first?.pages.first { return (document.index(for: first), found.filter { $0.pages.first == first }) }
        }
        let words = typed.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var best: (page: Int, words: Int)?
        for index in 0..<document.pageCount {
            guard let text = document.page(at: index)?.string else { continue }
            let said = words.filter { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.count
            if said > best?.words ?? 0 { best = (index, said) }
            if said == words.count { break }
        }
        guard let best, let page = document.page(at: best.page), let text = page.string as NSString? else { return nil }
        let marks = words.compactMap { word -> PDFSelection? in
            let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
            return range.location == NSNotFound ? nil : page.selection(for: range)
        }
        return (best.page, marks)
    }

    private func find() {
        guard let document = view.document, typed.count > 1 else {
            found = []
            view.highlightedSelections = nil
            return
        }
        found = document.findString(typed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for one in found { one.color = PlatformColor.systemYellow.withAlphaComponent(0.5) }
        view.highlightedSelections = found
        // From where one is reading, not from the start.
        foundAt = found.firstIndex { $0.pages.first.map { document.index(for: $0) >= page } ?? false } ?? 0
        showFound()
    }

    func step(back: Bool) {
        guard !found.isEmpty else { return refuse() }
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
        takeKeys()
    }

    private func takeKeys() {
        #if os(macOS)
        view.window?.makeFirstResponder(view)
        #endif
    }

    /// Nothing to do it to.
    private func refuse() {
        #if os(macOS)
        NSSound.beep()
        #else
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }

    // MARK: Kept

    /// Whether the PDF shown is on the web alone, and can be kept in the note.
    var canKeep: Bool {
        _ = store.indexRevision
        guard let address = paper?.address, address.hasPrefix("http"), let text = store.text(of: viewing.note), text.contains(address) else { return false }
        return ReaderHighlights.kept(in: text, of: address) == nil
    }
    private(set) var isKeeping = false

    func keep() {
        guard !isKeeping, canKeep, let address = paper?.address else { return }
        isKeeping = true
        Task {
            if !(await store.keep(paper: address, in: viewing.note)) { refuse() }
            isKeeping = false
        }
    }

    // MARK: Highlighted

    /// The words chosen, written into the note under the PDF, and marked here.
    func highlight() {
        guard let paper, let selection = view.currentSelection, let words = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return refuse() }
        store.highlight(words, of: paper.address, in: viewing.note)
        mark(selection)
        view.clearSelection()
    }

    private func mark(_ selection: PDFSelection) {
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let note = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                note.color = PlatformColor.systemYellow.withAlphaComponent(0.45)
                page.addAnnotation(note)
            }
        }
    }

    /// The passages the note keeps, marked where they are: each looked for
    /// on each page, its spaces and line breaks all one.
    private func markPassages() async {
        guard let document = view.document else { return }
        // Those of everything the note reads: a PDF kept from the web has its passages under its link there.
        let passages = Set((owners.map(\.address) + store.sources(path: viewing.note).map(\.address)).flatMap { store.highlights(in: viewing.note, of: $0) })
        var left = passages.map(PassageText.init).filter { !$0.words.isEmpty }
        for index in 0..<document.pageCount {
            guard !left.isEmpty, !isClosed else { return }
            guard let page = document.page(at: index), let text = page.string else { continue }
            let read = PassageText(text)
            left.removeAll { passage in
                guard let range = read.range(of: passage), let selection = page.selection(for: range) else { return false }
                mark(selection)
                return true
            }
            await Task.yield()
        }
    }

    #if os(macOS)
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
    #endif
}

#if os(macOS)
/// What a window's keys go to while it is over the river.
@MainActor
protocol ViewerHearing: AnyObject {
    var keyWindow: NSWindow? { get }
    func pressed(_ event: NSEvent) -> Bool
}

@MainActor
enum ViewerKeys {
    static let besideKey = "Viewer.beside"
    /// How wide the river's side of the window must be for what is looked at to stand beside it.
    static let roomBeside: CGFloat = 780
    /// How wide it stands at the window's right, beside the river: nothing, over it.
    static var width: CGFloat = 0

    /// Whether a place in a window is the viewer's: anywhere, when it is over the river.
    static func holds(_ point: CGPoint, in window: NSWindow) -> Bool {
        width == 0 || point.x >= (window.contentView?.bounds.width ?? 0) - width
    }

    /// Whether the window's keys are the viewer's: where what has them stands.
    static func hasKeys(in window: NSWindow) -> Bool {
        guard width > 0 else { return true }
        guard let view = window.firstResponder as? NSView else { return false }
        let place = view.convert(view.visibleRect, to: nil)
        return holds(CGPoint(x: place.midX, y: place.midY), in: window)
    }

    private static let shown = NSHashTable<AnyObject>.weakObjects()
    static func add(_ one: any ViewerHearing) { shown.add(one) }
    static func shown(in window: NSWindow) -> (any ViewerHearing)? {
        shown.allObjects.lazy.compactMap { $0 as? any ViewerHearing }.first { $0.keyWindow === window }
    }
}

extension ViewerModel: ViewerHearing {
    var keyWindow: NSWindow? { isClosed ? nil : view.window }
}
#endif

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

#if os(macOS)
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
#else
/// The document as it is shown: fitted to its room until it is pinched, which PDFKit sees to itself here.
final class ViewerPDFView: PDFView {
    var isZoomed = false
    func fit() { if !isZoomed { autoScales = true } }

    override func layoutSubviews() {
        // Its pages run under the home indicator: allowed for, it would open that much below a page's top.
        for case let scroll as UIScrollView in subviews { scroll.contentInsetAdjustmentBehavior = .never }
        super.layoutSubviews()
    }
}
#endif
