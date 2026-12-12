#if os(macOS)
import AppKit
import Prism
import SwiftUI
import XCTest
@testable import WeftKit

/// A card swiped aside: what each way does, and two fingers on a trackpad
/// told from a river being scrolled.
@MainActor
final class CardSwipeTests: XCTestCase {
    private func graph() throws -> (URL, GraphStore) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-swipe-\(UUID().uuidString)")
        for name in ["notes", "daily"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        try "# Plan\n\n- one\n".write(to: folder.appendingPathComponent("notes/plan.md"), atomically: true, encoding: .utf8)
        try "- a day\n".write(to: folder.appendingPathComponent("daily/2026-03-04.md"), atomically: true, encoding: .utf8)
        return (folder, try GraphStore(root: folder))
    }

    func testRightPutsANoteOrADayInTheInboxAndTakesItOut() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        for (path, title) in [("notes/plan.md", "Plan"), ("daily/2026-03-04.md", "2026-03-04")] {
            let into = SwipeAction.inbox(store, path: path, title: title)
            XCTAssertEqual(into.name, "Inbox")
            into.run()
            XCTAssertTrue(store.isInInbox(path), path)
            let out = SwipeAction.inbox(store, path: path, title: title)
            XCTAssertEqual(out.name, "Out of Inbox")
            out.run()
            XCTAssertFalse(store.isInInbox(path), path)
        }
    }

    func testLeftClosesOrArchivesADayToo() throws {
        let (folder, store) = try graph()
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        store.newRiver()
        store.open(name: "2026-03-04")
        let river = store.river
        let card = try XCTUnwrap(river.cards.first)
        let actions = SwipeAction.away(store, card: card, draft: store.draft(path: card.path, title: card.title), in: river)
        XCTAssertEqual(actions.map(\.name), ["Close", "Archive"])
        actions[1].run()
        XCTAssertTrue(store.isArchived(card.path))
        XCTAssertNil(river.card(card.id))
        XCTAssertTrue(try store.engine.read(path: card.path)?.contains("archived: true") == true)
    }

    func testASweepIsAcrossOrDownFromHowItStarts() {
        var across = Sweep()
        across.add(1, 0)
        XCTAssertEqual(across.lean, .undecided)
        across.add(4, 1)
        XCTAssertEqual(across.lean, .across)
        across.add(0, 40)
        XCTAssertEqual(across.lean, .across)
        var down = Sweep()
        down.add(0, -1)
        XCTAssertEqual(down.lean, .down)
        var slanted = Sweep()
        slanted.add(5, 3)
        XCTAssertEqual(slanted.lean, .down)
    }

    /// A card in a window, swept over: far, its outer action is done; a little, it waits; down, nothing.
    func testTwoFingersOverACardDoWhatItsSwipeDoes() async throws {
        var done: [String] = []
        let card = Color.white.frame(width: 600, height: 200).modifier(CardSwipe(
            leading: [SwipeAction(name: "Inbox", symbol: "tray", tint: .blue) { done.append("inbox") }],
            trailing: [SwipeAction(name: "Close", symbol: "xmark", tint: .gray) { done.append("close") }],
            enabled: true
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VStack(spacing: 0) { card; Spacer(minLength: 0) }.frame(width: 600, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let over = NSPoint(x: 300, y: 300), below = NSPoint(x: 300, y: 50)

        func sweep(_ dx: CGFloat, _ dy: CGFloat = 0, at point: NSPoint) async throws -> [CardSweeps.Answer] {
            var answers = [CardSweeps.hear(.began, dx: dx / 10, dy: dy / 10, at: point, in: window)]
            for _ in 1..<10 {
                answers.append(CardSweeps.hear(.changed, dx: dx / 10, dy: dy / 10, at: point, in: window))
                try await Task.sleep(for: .milliseconds(10))
            }
            answers.append(CardSweeps.hear(.ended, dx: 0, dy: 0, at: point, in: window))
            try await Task.sleep(for: .milliseconds(500))
            return answers
        }

        let right = try await sweep(400, at: over)
        XCTAssertTrue(right.allSatisfy { $0 == .taken })
        XCTAssertEqual(done, ["inbox"])
        _ = try await sweep(-400, at: over)
        XCTAssertEqual(done, ["inbox", "close"])
        // A little way: open, and nothing done; the river scrolled, it closes.
        _ = try await sweep(80, at: over)
        let down = try await sweep(0, -100, at: over)
        XCTAssertTrue(down.allSatisfy { $0 == .scrolling })
        XCTAssertEqual(done, ["inbox", "close"])
        // Beside the card: not its.
        let beside = try await sweep(400, at: below)
        XCTAssertTrue(beside.allSatisfy { $0 == .elsewhere })
        XCTAssertEqual(done, ["inbox", "close"])
        window.close()
    }
}
#endif
