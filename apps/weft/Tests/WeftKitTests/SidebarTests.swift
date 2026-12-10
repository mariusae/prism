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
        XCTAssertEqual(store.otherSavedRivers.map(\.name), ["Alpha", "Beta", "Gamma"])
        // Dragged onto another (the phone), and a step at a time (the menus).
        store.moveSavedRiver("Gamma", before: "Alpha")
        XCTAssertEqual(store.otherSavedRivers.map(\.name), ["Gamma", "Alpha", "Beta"])
        store.moveSavedRiver("Gamma", by: 1)
        XCTAssertEqual(store.otherSavedRivers.map(\.name), ["Alpha", "Gamma", "Beta"])
        store.moveSavedRiver("Alpha", before: nil)
        XCTAssertEqual(store.otherSavedRivers.map(\.name), ["Gamma", "Beta", "Alpha"])
        store.orderSavedRivers(["Gamma", "Alpha", "Beta"])
        XCTAssertEqual(store.otherSavedRivers.map(\.name), ["Gamma", "Alpha", "Beta"])
        // Opened again — as another device would — the order is the files'.
        store.close()
        let again = try GraphStore(root: folder)
        defer { again.close() }
        XCTAssertEqual(again.otherSavedRivers.map(\.name), ["Gamma", "Alpha", "Beta"])
    }

    /// Home is always there, first, and where Weft opens.
    func testHomeIsMadeAndShownFirst() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.river.name, GraphStore.homeRiver)
        XCTAssertEqual(store.river.icon, "house")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("rivers/Home.md").path))
        XCTAssertEqual(store.numberedRivers.first, GraphStore.homeRiver)
        // Gone elsewhere, and opened again: Home first again.
        store.newRiver()
        store.close()
        let again = try GraphStore(root: folder)
        defer { again.close() }
        XCTAssertEqual(again.river.name, GraphStore.homeRiver)
    }

    func testRiversNotSavedGoOnTheirOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-passing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        for name in ["one", "two", "three", "four"] {
            try "# \(name.capitalized)\n\n- words\n".write(to: folder.appendingPathComponent("notes/\(name).md"), atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("rivers"), withIntermediateDirectories: true)
        try "".write(to: folder.appendingPathComponent("rivers/Work.md"), atomically: true, encoding: .utf8)
        let store = try GraphStore(root: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }

        // Made, and left with nothing in it: gone.
        store.openSaved("Work")
        store.newRiver()
        let empty = store.river.id
        store.openSaved("Work")
        XCTAssertFalse(store.rivers.contains { $0.id == empty })

        // Four with a note each: the first shown goes; the saved river stays.
        var made: [UUID] = []
        for name in ["One", "Two", "Three", "Four"] {
            store.newRiver()
            store.open(name: name)
            made.append(store.river.id)
        }
        store.openSaved("Work")
        XCTAssertEqual(store.unsavedRivers.map(\.id), Array(made.suffix(3)))
        XCTAssertEqual(store.river.name, "Work")
        XCTAssertTrue(store.rivers.contains { $0.name == "Work" })
    }
}
