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
