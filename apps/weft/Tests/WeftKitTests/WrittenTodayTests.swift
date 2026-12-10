import Foundation
import Prism
import XCTest
@testable import WeftKit

/// Today's card lists what was written in today: Stamp with Today, by itself.
@MainActor
final class WrittenTodayTests: XCTestCase {
    func testNotesWrittenTodayAreListedAndOldOnesAreNot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-today-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        let fresh = folder.appendingPathComponent("notes/fresh.md")
        let old = folder.appendingPathComponent("notes/old.md")
        try "# Fresh\n\n- now\n".write(to: fresh, atomically: true, encoding: .utf8)
        try "# Old\n\n- then\n".write(to: old, atomically: true, encoding: .utf8)
        let lastWeek = Date().addingTimeInterval(-7 * 86400)
        try FileManager.default.setAttributes([.modificationDate: lastWeek], ofItemAtPath: old.path)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let written = store.writtenToday()
        XCTAssertTrue(written.contains("notes/fresh.md"), "\(written)")
        XCTAssertFalse(written.contains("notes/old.md"), "\(written)")
    }
}

/// A new note is stamped with the day it is made; the stamp can be taken off.
@MainActor
final class NewNoteStampTests: XCTestCase {
    func testNewNotesAreStampedWithTodayAndTheStampComesOff() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-stamp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let today = Days.name(Date())
        func file(_ path: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)) ?? "" }

        let untitled = try XCTUnwrap(store.newNote())
        XCTAssert(file(untitled.path).contains(today), file(untitled.path))
        let named = try XCTUnwrap(store.newPage(title: "Plans"))
        let draft = store.draft(path: named.path, title: "Plans")
        XCTAssertTrue(draft.isStamped(today), file(named.path))
        let day = try XCTUnwrap(store.related(draft.related).first { $0.isDay })
        draft.unrelate(day.written)
        draft.saveNow()
        XCTAssertFalse(draft.isStamped(today))
        XCTAssertFalse(file(named.path).contains(today), file(named.path))
    }
}

/// A note closed with nothing in it is deleted, not kept; one with words stays.
@MainActor
final class EmptyNoteTests: XCTestCase {
    func testAnEmptyNoteIsDeletedWhenClosed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path) }
        let river = try XCTUnwrap(store.river)

        // Made, written in, and the words taken out again: only its day stamp is left.
        let empty = try XCTUnwrap(store.newNote())
        let draft = store.draft(path: empty.path, title: empty.title)
        XCTAssertTrue(exists(empty.path))
        XCTAssertTrue(draft.isBlank && draft.isUntitled)
        let id = try XCTUnwrap(river.cards.first { $0.path == empty.path }?.id)
        store.close(id, in: river)
        XCTAssertFalse(exists(empty.path))

        // A note with words in it is closed and kept.
        let kept = try XCTUnwrap(store.newPage(title: "Kept"))
        let keptDraft = store.draft(path: kept.path, title: "Kept")
        keptDraft.saveNow()
        let keptID = try XCTUnwrap(river.cards.first { $0.path == kept.path }?.id)
        store.close(keptID, in: river)
        XCTAssertTrue(exists(kept.path))
    }
}

/// Prose is how a note is written, asked again as it is written.
@MainActor
final class ProseAsWrittenTests: XCTestCase {
    func testANoteTurnsProseAsItsRowsBecomeParagraphs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-prose-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try "# Essay\n\n- one\n- two\n".write(to: folder.appendingPathComponent("notes/essay.md"), atomically: true, encoding: .utf8)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let draft = store.draft(path: "notes/essay.md", title: "Essay")
        XCTAssertFalse(draft.isProse)
        // Delete at the start of each row's words: their marks off, paragraphs.
        for word in ["two", "one"] {
            let at = UInt32((draft.editor.text() as NSString).range(of: word).location)
            _ = draft.editor.perform(selectionStart: at, selectionEnd: at, command: .deleteBackward)
            draft.changed()
        }
        XCTAssertTrue(draft.isProse, draft.editor.markdown())
    }
}
