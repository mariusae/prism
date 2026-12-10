import Foundation
import Prism
import XCTest
@testable import WeftKit

/// Move to River on a date: the card goes now, and comes back on its day.
@MainActor
final class ReturnLaterTests: XCTestCase {
    func testACardMovedOnADateComesBackToItsRiverThatDay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-return-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("rivers"), withIntermediateDirectories: true)
        try "# Plan\n\n- one\n".write(to: folder.appendingPathComponent("notes/plan.md"), atomically: true, encoding: .utf8)
        try "".write(to: folder.appendingPathComponent("rivers/Work.md"), atomically: true, encoding: .utf8)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        func file(_ path: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)) ?? "" }

        store.open(name: "Plan")
        let card = try XCTUnwrap(store.river.cards.first)
        let day = Calendar.current.date(byAdding: .day, value: 3, to: Date())!
        store.moveOnDate(card.id, from: store.river, to: "Work", on: day)
        XCTAssertFalse(store.river.cards.contains { $0.path == card.path })
        XCTAssert(file(card.path).contains("returns: \(Days.name(day))"), file(card.path))
        XCTAssert(file(card.path).contains("returns_to: Work"), file(card.path))

        // Not yet: it waits.
        store.bringBackDue(now: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        XCTAssertFalse(file("rivers/Work.md").lowercased().contains("plan"), file("rivers/Work.md"))

        // Its day: back at the head of Work, its fields gone.
        store.bringBackDue(now: day)
        XCTAssert(file("rivers/Work.md").lowercased().contains("plan"), file("rivers/Work.md"))
        XCTAssertFalse(file(card.path).contains("returns"), file(card.path))
    }
}
