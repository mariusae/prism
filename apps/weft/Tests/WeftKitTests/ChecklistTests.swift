import Foundation
import Prism
import XCTest
@testable import WeftKit

/// How far along a note's checklist is: the ring beside its title.
@MainActor
final class ChecklistTests: XCTestCase {
    func testFoldingARowDoesNotChangeHowFarAlongTheNoteIs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-checklist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        func rows(_ mark: String) -> String { "# Trip\n\n- Pack\(mark)\n  - [x] Tickets\n  - [ ] Bags\n    - [ ] Labels\n- [x] Book\(mark)\n  - [ ] Pay\n" }
        try rows("").write(to: folder.appendingPathComponent("notes/open.md"), atomically: true, encoding: .utf8)
        try rows(" <!-- folded -->").write(to: folder.appendingPathComponent("notes/folded.md"), atomically: true, encoding: .utf8)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        for name in ["open", "folded"] {
            let counted = try XCTUnwrap(store.draft(path: "notes/\(name).md", title: name).checklist)
            XCTAssertEqual([counted.done, counted.total], [2, 5], name)
        }
    }
}
