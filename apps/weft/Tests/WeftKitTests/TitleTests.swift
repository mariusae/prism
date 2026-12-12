import Foundation
import Prism
import XCTest
@testable import WeftKit

/// What a note is called: one thing, wherever it is asked.
@MainActor
final class TitleTests: XCTestCase {
    private let stamped = "notes/2026-11-23-205301.md"

    private func graph() throws -> (URL, GraphStore) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-title-\(UUID().uuidString)")
        for name in ["notes", "daily"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        try "---\nrelated: [2026-11-23]\n---\n- ------\n- Formal Methods for mc2\n- Tianyin\n".write(to: folder.appendingPathComponent(stamped), atomically: true, encoding: .utf8)
        try "# Plan\n\nSee [[2026-11-23-205301]].\n".write(to: folder.appendingPathComponent("notes/plan.md"), atomically: true, encoding: .utf8)
        try "- a day\n".write(to: folder.appendingPathComponent("daily/2026-11-23.md"), atomically: true, encoding: .utf8)
        return (folder, try GraphStore(root: folder))
    }

    func testAnUntitledNoteIsCalledByItsFirstWordsEverywhere() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let called = "Formal Methods for mc2"
        // Before it is opened, and once it is.
        XCTAssertEqual(store.title(of: stamped), called)
        XCTAssertEqual(store.linkLabel("2026-11-23-205301"), called)
        XCTAssertEqual(store.related(["2026-11-23-205301"]).first?.title, called)
        let page = try XCTUnwrap(try store.engine.page(path: stamped))
        XCTAssertEqual(page.title, called)
        XCTAssertEqual(page.name, "2026-11-23-205301")
        XCTAssertEqual(try store.engine.search(typed: "Formal", limit: 3).first?.title, called)
        let draft = store.draft(path: stamped, title: "anything")
        XCTAssertEqual(draft.title, called)
        XCTAssertEqual(store.title(of: stamped), called)
        XCTAssertEqual(draft.summary, "Tianyin", "its first words are not said twice")
        // A river of it, and what its query says.
        store.openAsRiver(path: stamped, title: draft.title)
        XCTAssertEqual(store.title(of: store.river), called)
        XCTAssertTrue(store.querySummary(of: store.river).contains("Linking to \(called)"), store.querySummary(of: store.river))
        // What says which note it is, is its file's name.
        XCTAssertEqual(store.linkName(path: stamped, title: draft.title), "2026-11-23-205301")
        XCTAssertEqual(draft.ownName, "2026-11-23-205301")
    }

    func testADayIsCalledByItsDateAndLinkedByItsName() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        for path in ["daily/2026-11-23.md", "daily/2026-11-24.md"] {
            let name = String(path.dropFirst(6).dropLast(3))
            XCTAssertEqual(store.title(of: path), Days.shown(name))
            XCTAssertEqual(store.draft(path: path, title: name).title, Days.shown(name))
            XCTAssertEqual(store.linkName(path: path, title: Days.shown(name)), name, "written yet or not")
        }
    }

    /// Already called by its first line, it is still titled by it when asked to be.
    func testMakingTheFirstLineTheTitleWritesIt() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let path = "notes/2026-11-24-090000.md"
        try "- Ads paper\n- read it\n".write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let draft = store.draft(path: path, title: "")
        XCTAssertEqual(draft.title, "Ads paper")
        XCTAssertTrue(draft.titleByFirstLine())
        XCTAssertFalse(draft.isUntitled)
        XCTAssertEqual(draft.title, "Ads paper")
        XCTAssertEqual(try store.engine.read(path: path), "# Ads paper\n- read it\n")
        // And typed as the title, with the line left where it is.
        let other = store.draft(path: stamped, title: "")
        other.rename(to: "Formal Methods for mc2")
        XCTAssertFalse(other.isUntitled)
        XCTAssertTrue(try store.engine.read(path: stamped)?.contains("# Formal Methods for mc2\n") == true)
    }

    func testAPageNotWrittenYetGoesByTheNameItWasAskedForBy() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let draft = store.draft(path: "notes/a-new-page.md", title: "A New Page")
        XCTAssertEqual(draft.title, "A New Page")
        XCTAssertEqual(store.linkName(path: "notes/a-new-page.md", title: "A New Page"), "A New Page")
    }
}
