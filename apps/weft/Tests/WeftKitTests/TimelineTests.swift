import Prism
import XCTest
@testable import WeftKit

/// The days, one after another.
@MainActor
final class TimelineTests: XCTestCase {
    private var folder: URL!
    private var store: GraphStore!
    private let today = Days.name(Date())

    /// A day's name, so many days from today.
    private func day(_ days: Int) -> String { Days.name(Calendar.current.date(byAdding: .day, value: days, to: Date())!) }

    private func write(_ path: String, _ text: String) throws {
        try text.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("weft-timeline-\(UUID().uuidString)")
        for name in ["notes", "daily", "weekly"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        for days in [-1, -5, 10] { try write("daily/\(day(days)).md", "- Said on \(days)\n") }
        try write("daily/\(day(-3)).md", "")
        try write("weekly/2026-W40.md", "- A week\n")
        try write("notes/ada.md", "# Ada\n\n- Words\n")
        store = try GraphStore(root: folder)
        store.showTimeline()
    }

    override func tearDown() async throws {
        store.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private var shown: [String] { store.river.all.map(\.title) }

    func testOrderAndGaps() {
        let days = Timeline.days(written: ["2026-03-01", "2026-03-09", "2026-02-27", "2026-03-20"], asked: ["2026-03-12"], today: "2026-03-10")
        XCTAssertEqual(days, [.init(name: "2026-02-27", gap: 1), .init(name: "2026-03-01", gap: 7), .init(name: "2026-03-09"), .init(name: "2026-03-10", gap: 1),
                              .init(name: "2026-03-12", gap: 7), .init(name: "2026-03-20")])
    }

    /// A day is as long as it is: the clocks going forward or back put no day between two.
    func testGapsAcrossClockChanges() {
        for pair in [("2026-03-07", "2026-03-09"), ("2026-10-31", "2026-11-02"), ("2026-03-28", "2026-03-30"), ("2026-10-24", "2026-10-26")] {
            XCTAssertEqual(Timeline.days(written: [pair.0, pair.1], asked: [], today: pair.1).first?.gap, 1)
        }
    }

    func testGapsInWords() {
        XCTAssertEqual([1, 3, 59, 60, 400, 800].map(Timeline.said(gap:)), ["1 day", "3 days", "59 days", "2 months", "13 months", "2 years"])
    }

    func testInOrderAndBlankDaysLeftOut() {
        XCTAssertTrue(store.river.isTimeline)
        XCTAssertEqual(shown, [day(-5), day(-1), today, day(10)])
        XCTAssertFalse(store.river.all.contains { $0.folded })
        // Opened, it is on today; left partway, where it was read; and on another day, on today again.
        let card = { self.store.river.placeRead.flatMap { self.store.river.card($0.card) }?.title }
        XCTAssertEqual(card(), today)
        store.river.scrolled = .init(spot: store.river.all[0].spot, offset: 30)
        store.find(for: store.river)
        XCTAssertEqual(card(), day(-5))
        store.river.take(days: [day(-5), today], today: day(1))
        XCTAssertEqual(card(), today)
    }

    /// The app closed and opened again the same day, the timeline is where it was
    /// read; opened on another day, it is on today.
    func testPlaceKeptTheSameDay() throws {
        let river = store.river
        river.scrolled = .init(spot: river.all[0].spot, offset: 30)
        var kept = river.kept
        let again = River(kept: kept)
        again.take(days: [day(-5), day(-1)])
        XCTAssertEqual(again.placeRead.flatMap { again.card($0.card) }?.title, day(-5))
        XCTAssertEqual(again.placeRead?.into, 30)
        kept.readOn = day(-1)
        let later = River(kept: kept)
        later.take(days: [day(-5), day(-1)])
        XCTAssertEqual(later.placeRead.flatMap { later.card($0.card) }?.title, today)
    }

    /// Picked in the calendar, a day with nothing in it is put where it goes, to be written in.
    func testEmptyDayGoneTo() {
        store.open(name: day(-3), after: nil)
        XCTAssertEqual(shown, [day(-5), day(-3), day(-1), today, day(10)])
        XCTAssertEqual(store.river.selected.flatMap { store.river.card($0) }?.title, day(-3))
        XCTAssertTrue(store.river.isTimeline)
    }

    /// A note that is no day's opens at Home, and Back comes back to the day.
    func testLinkOutAndBack() {
        let from = store.river.all[1].id
        store.river.selected = from
        store.open(name: "Ada", after: from)
        XCTAssertEqual(store.river.name, GraphStore.homeRiver)
        XCTAssertEqual(store.river.cards.first?.path, "notes/ada.md")
        store.goBack()
        XCTAssertTrue(store.river.isTimeline)
        XCTAssertEqual(store.river.selected, from)
        XCTAssertEqual(shown, [day(-5), day(-1), today, day(10)])
    }

    func testNewNoteIsMadeAtHome() {
        let card = store.newNote()
        XCTAssertEqual(store.river.name, GraphStore.homeRiver)
        XCTAssertEqual(store.river.writing, card?.id)
    }

    /// Nothing in it is closed, folded or moved, and its file stays as it was made.
    func testDaysStay() throws {
        let file = folder.appendingPathComponent("rivers/Timeline.md")
        let before = try String(contentsOf: file, encoding: .utf8)
        let first = store.river.all[1].id
        store.close(first, in: store.river)
        store.river.toggleFold(first)
        store.river.setAllFolded(true)
        store.river.move(first, toPlace: 0)
        store.open(name: day(-3), after: nil)
        store.rememberRivers()
        XCTAssertEqual(shown, [day(-5), day(-3), day(-1), today, day(10)])
        XCTAssertFalse(store.river.all.contains { $0.folded })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), before)
    }

    /// Found in a day not shown yet, the place is where the word is once it is:
    /// a link to a day reads as its date, which is not what the note says.
    func testFoundWhereItWillBeShown() throws {
        store.close()
        try write("daily/\(day(-1)).md", "- Since [[2025-03-17]]\n- The word sought\n")
        store = try GraphStore(root: folder)
        store.showTimeline()
        store.finding.show()
        store.finding.typed = "sought"
        let hit = try XCTUnwrap(store.finding.hits.first)
        let editor = store.draft(path: "daily/\(day(-1)).md", title: "").editor
        let shown = editor.text() as NSString
        XCTAssertTrue(shown.contains("Mar 17, 2025"))
        XCTAssertEqual(shown.substring(with: hit.range), "sought")
    }

    /// A day whose words are all taken out stays while it is written in.
    func testDayBeingWrittenInStays() {
        let id = store.river.all[1].id
        store.river.writing = id
        store.river.take(days: [day(-5)])
        XCTAssertEqual(shown, [day(-5), day(-1), today])
        XCTAssertEqual(store.river.all[1].id, id)
    }

    /// A river of that name made by hand is only a river.
    func testARiverOfThatNameIsLeftAlone() throws {
        store.close()
        try? FileManager.default.removeItem(at: folder)
        for name in ["notes", "rivers"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        try write("notes/ada.md", "# Ada\n\n- Words\n")
        try write("rivers/Timeline.md", "---\n---\n- [[Ada]]\n")
        store = try GraphStore(root: folder)
        store.showTimeline()
        XCTAssertFalse(store.river.isTimeline)
        XCTAssertEqual(store.river.cards.map(\.path), ["notes/ada.md"])
    }

    /// The bar beside the timeline: a month each, as many days as are in it; three empty months or more, folded.
    func testScrubberMonths() {
        let stretches = Timeline.stretches(days: ["2021-10-02", "2021-10-09", "2021-12-01", "2022-05-03", "2022-05-04", "2022-05-30"])
        XCTAssertEqual(stretches, [
            .month(year: 2021, month: 10, days: ["2021-10-02", "2021-10-09"]),
            .month(year: 2021, month: 11, days: []),
            .month(year: 2021, month: 12, days: ["2021-12-01"]),
            .fold(months: 4),
            .month(year: 2022, month: 5, days: ["2022-05-03", "2022-05-04", "2022-05-30"]),
        ])
        // Five stretches, a fold 0.6 of a month: 4.6 units, of 46 points.
        XCTAssertEqual(Timeline.day(at: 1, in: stretches, height: 46), "2021-10-02")
        XCTAssertEqual(Timeline.day(at: 9, in: stretches, height: 46), "2021-10-09")
        // An empty month, or a fold, is the day before it.
        XCTAssertEqual(Timeline.day(at: 15, in: stretches, height: 46), "2021-10-09")
        XCTAssertEqual(Timeline.day(at: 33, in: stretches, height: 46), "2021-12-01")
        XCTAssertEqual(Timeline.day(at: 45, in: stretches, height: 46), "2022-05-30")
        XCTAssertEqual(Timeline.y(of: "2021-12-01", in: stretches, height: 46), 25)
        XCTAssertEqual(Timeline.said(stretches[4]), "May 2022 · 3 days")
    }
}
