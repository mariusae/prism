import Foundation
import Prism
import XCTest
@testable import WeftKit

/// The sidebar's rivers, in the order dragged: kept in their files.
@MainActor
final class SidebarTests: XCTestCase {
    func testRiversArePutInOrderAndKeptSoInTheirFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("rivers"), withIntermediateDirectories: true)
        for name in ["Alpha", "Beta", "Gamma"] {
            try "".write(to: folder.appendingPathComponent("rivers/\(name).md"), atomically: true, encoding: .utf8)
        }
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.savedRivers.map(\.name), ["Alpha", "Beta", "Gamma"])
        store.orderSavedRivers(["Gamma", "Alpha", "Beta"])
        XCTAssertEqual(store.savedRivers.map(\.name), ["Gamma", "Alpha", "Beta"])
        // Opened again — as another device would — the order is the files'.
        store.close()
        let again = try GraphStore(root: folder)
        defer { again.close() }
        XCTAssertEqual(again.savedRivers.map(\.name), ["Gamma", "Alpha", "Beta"])
    }
}
