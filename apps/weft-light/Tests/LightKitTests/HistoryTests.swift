import Foundation
import LightKit
import Testing

@Test func historyGoesBackAndForwardKeepingWhereItWasScrolled() {
    var history = History(.today)
    history.go(to: .river("Work"), leaving: 120)
    history.go(to: .note("notes/a.md"), leaving: 40)
    #expect(history.canGoBack && !history.canGoForward)
    #expect(history.goBack(leaving: 7) == History.Entry(place: .river("Work"), scroll: 40))
    #expect(history.goBack(leaving: 0) == History.Entry(place: .today, scroll: 120))
    #expect(history.goBack(leaving: 0) == nil)
    #expect(history.goForward(leaving: 0)?.place == .river("Work"))
    #expect(history.goForward(leaving: 0) == History.Entry(place: .note("notes/a.md"), scroll: 7))
}

@Test func goingSomewhereNewForgetsWhatWasAhead() {
    var history = History(.today)
    history.go(to: .river("Work"), leaving: 0)
    _ = history.goBack(leaving: 0)
    history.go(to: .river("Garden"), leaving: 0)
    #expect(!history.canGoForward)
    // Where it already is is nowhere new.
    history.go(to: .river("Garden"), leaving: 0)
    #expect(history.back.count == 1)
}

@Test func daysAreNamedByTheirDate() {
    var parts = DateComponents()
    (parts.year, parts.month, parts.day) = (2026, 12, 5)
    let date = Calendar(identifier: .gregorian).date(from: parts)!
    #expect(Days.path(of: date) == "daily/2026-12-05.md")
    #expect(Days.date(of: "daily/2026-12-05.md").map(Days.path(of:)) == "daily/2026-12-05.md")
    #expect(Days.date(of: "notes/2026-12-05.md") == nil)
    #expect(Days.nearName(of: date, now: date) == "Today")
    #expect(Days.nearName(of: date, now: date.addingTimeInterval(86_400)) == "Yesterday")
}
