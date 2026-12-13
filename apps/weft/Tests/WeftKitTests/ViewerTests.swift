import AppKit
import PDFKit
import Prism
@testable import PrismEditor
import XCTest
@testable import WeftKit

/// Pictures and PDFs, in a note and looked at over the river.
@MainActor
final class ViewerTests: XCTestCase {
    private var folder: URL!
    private var store: GraphStore!
    private var window: NSWindow!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-viewer-\(UUID().uuidString)")
        for name in ["notes", "assets"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        try paper(pages: 3).write(to: folder.appendingPathComponent("assets/paper.pdf"))
        try "# Read\n\n- ![](assets/paper.pdf)\n- After\n".write(to: folder.appendingPathComponent("notes/read.md"), atomically: true, encoding: .utf8)
        store = try GraphStore(root: folder)
        UserDefaults.standard.removeObject(forKey: "Viewer.papersScroll")
        Carousels.shared.set(0, for: [EditorPicture(address: "assets/paper.pdf")])
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "Viewer.papersScroll")
        store.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// A PDF whose every page breaks its one sentence over lines.
    private func paper(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSString(string: "Page \(page) says that small\nthings add up over time.").draw(at: NSPoint(x: 20, y: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func looked() async -> ViewerModel {
        let viewing = Viewing(pictures: [EditorPicture(address: "assets/paper.pdf")], note: "notes/read.md", title: "Read")
        store.viewing = viewing
        let model = ViewerModel(viewing: viewing, store: store)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = model.view
        await model.load()
        try? await Task.sleep(for: .milliseconds(100))
        return model
    }

    private func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    func testAPDFIsShownAsItsPages() {
        XCTAssertEqual(Slide.all([EditorPicture(address: "assets/paper.pdf"), EditorPicture(address: "assets/a.png")], in: store).map(\.page), [0, 1, 2, nil])
        // One that is not there is still said, not dropped.
        XCTAssertEqual(Slide.all([EditorPicture(address: "assets/gone.pdf")], in: store).count, 1)
    }

    func testKeysTurnAndCloseTheViewerAndTheNoteGoesAlong() async {
        let model = await looked()
        XCTAssertEqual(model.count, 3)
        XCTAssertTrue(model.isPaper)
        XCTAssertTrue(ViewerModel.shown(in: window) === model)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        XCTAssertTrue(model.pressed(key(right, 124)))
        XCTAssertEqual(model.page, 1)
        model.toggleScrolls()
        XCTAssertEqual(model.page, 1)
        _ = model.pressed(key(right, 124)); _ = model.pressed(key(right, 124))
        XCTAssertEqual(model.page, 2)
        XCTAssertEqual(Carousels.shared.index(for: model.viewing.pictures, of: 3), 2)
        _ = model.pressed(key(left, 123))
        XCTAssertEqual(model.page, 1)
        // ⌘⌫ would delete the note under it.
        XCTAssertTrue(model.pressed(key("\u{7F}", 51, .command)))
        XCTAssertNotNil(store.text(of: "notes/read.md"))
        XCTAssertTrue(model.pressed(key("\u{1B}", 53)))
        XCTAssertNil(store.viewing)
        XCTAssertNil(ViewerModel.shown(in: window))
    }

    func testAPassageHighlightedIsWrittenInTheNoteAndMarkedAgain() async throws {
        let model = await looked()
        let document = try XCTUnwrap(model.view.document)
        let page = try XCTUnwrap(document.page(at: 1))
        let text = try XCTUnwrap(page.string) as NSString
        let from = text.range(of: "small").location, to = NSMaxRange(text.range(of: "add up"))
        model.view.setCurrentSelection(page.selection(for: NSRange(location: from, length: to - from)), animate: false)
        model.highlight()
        XCTAssertEqual(store.text(of: "notes/read.md"), "# Read\n\n- ![](assets/paper.pdf)\n  - > small things add up\n- After\n")
        XCTAssertEqual(page.annotations.count, 2)
        model.close()
        let again = await looked()
        XCTAssertFalse(try XCTUnwrap(again.view.document?.page(at: 0)).annotations.isEmpty, "marked where it is first found")
    }

    func testWordsAreFound() async {
        let model = await looked()
        model.typed = "page 2"
        XCTAssertEqual(model.found.count, 1)
        XCTAssertEqual(model.page, 1)
        model.stopFinding()
        XCTAssertTrue(model.found.isEmpty)
    }

    func testAPDFDroppedKeepsItsNameAndItsBytes() throws {
        let file = folder.appendingPathComponent("Good Paper.pdf")
        let bytes = paper(pages: 1)
        try bytes.write(to: file)
        let board = NSPasteboard(name: .init("weft-viewer-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([file as NSURL])
        let dropped = try XCTUnwrap(NoteTextView.pictures(on: board).first)
        let path = try XCTUnwrap(store.savePicture(data: dropped.data, fileExtension: dropped.fileExtension, name: dropped.name))
        XCTAssertTrue(path.lowercased().contains("good") && path.hasSuffix(".pdf"), path)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(path)), bytes)
    }

    func testACarouselIsNoWiderThanItsWidestPage() {
        let pages = Array(repeating: CGSize(width: 612, height: 792), count: 8)
        let size = Carousels.size(pages, width: nil, room: 700)
        XCTAssertEqual(size.height, Carousels.maxHeight + Carousels.dotsRoom)
        XCTAssertEqual(size.width, 401)
        // And small pictures are not blown up.
        XCTAssertEqual(Carousels.size([CGSize(width: 200, height: 100)], width: nil, room: 700, dots: false), CGSize(width: 200, height: 100))
    }
}
