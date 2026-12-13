import Foundation
import Prism
import SwiftUI

/// The days, one after another: today at the top, and under it every day
/// with something written in it, back to the first. Each is the day's own
/// note, written in where it stands. A river like any other as far as the
/// lists and the keys go — a query's, `rivers/Timeline.md` — but drawn as
/// a journal is, with no frames, and nothing in it folded or closed.
///
/// What the days hold is for `Timeline` to say; the river (`River.take(days:)`)
/// keeps their cards; the Mac's and the phone's river views draw them.
enum Timeline {
    /// What one day's card is, of those shown.
    struct Day: Equatable {
        /// The day's name: `2026-12-13`.
        var name: String
        /// Whole days with nothing in them between this and the next one down.
        var gap = 0
    }

    /// The days shown, the latest first, of those `written`: today always,
    /// and those `asked` for though there is nothing in them yet. Those after
    /// today only when they are asked to be shown (`upcoming`), or asked for by name.
    static func days(written: some Sequence<String>, asked: Set<String>, today: String, upcoming: Bool) -> (days: [Day], later: Int) {
        // A day's name sorts as its date does.
        let written = Set(written)
        let later = written.filter { $0 > today }
        var names = written.union(asked)
        names.insert(today)
        if !upcoming { names.subtract(later.subtracting(asked)) }
        let ordered = names.filter { Days.date($0) != nil }.sorted(by: >)
        let calendar = Calendar(identifier: .gregorian)
        let dates = ordered.map { Days.date($0) ?? .distantPast }
        let days = ordered.indices.map { index in
            let next = index + 1
            guard next < dates.count else { return Day(name: ordered[index]) }
            let apart = calendar.dateComponents([.day], from: dates[next], to: dates[index]).day ?? 1
            return Day(name: ordered[index], gap: max(apart - 1, 0))
        }
        return (days, later.count)
    }

    /// A stretch of days with nothing in them, in words: "3 days", "2 months".
    static func said(gap days: Int) -> String {
        func count(_ number: Int, _ one: String) -> String { "\(number) \(one)\(number == 1 ? "" : "s")" }
        if days < 60 { return count(days, "day") }
        if days < 730 { return count(days / 30, "month") }
        return count(days / 365, "year")
    }

    /// The day a note's path is of: `daily/2026-12-13.md`; nil for any other note.
    static func day(of path: String) -> String? {
        guard path.hasPrefix("daily/"), path.hasSuffix(".md") else { return nil }
        let name = String(path.dropFirst(6).dropLast(3))
        return Days.date(name) == nil ? nil : name
    }

    static func path(of day: String) -> String { "daily/\(day).md" }

    /// A day as the timeline heads it: "Sunday, December 13" — its year too, when it is not this one.
    static func heading(_ day: String, now: Date = Date()) -> String {
        guard let date = Days.date(day) else { return day }
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.weekday(.wide).month(.wide).day() : .dateTime.weekday(.wide).month(.wide).day().year())
    }

    /// The month a day is in: "December 2026".
    static func month(_ day: String) -> String { (Days.date(day) ?? Date()).formatted(.dateTime.month(.wide).year()) }
}

extension GraphStore {
    /// The river of the days.
    public static let timelineRiver = "Timeline"
    static let timelineQuery = "is: day\nis not: blank\nsort: -title"

    /// The timeline, made if there is no river of its name. One made by hand is left as it is.
    func ensureTimeline() {
        let file = root.appendingPathComponent("rivers/\(Self.timelineRiver).md")
        if !FileManager.default.fileExists(atPath: file.path) {
            _ = try? engine.saveRiver(name: Self.timelineRiver, river: SavedRiver(cards: [], query: Self.timelineQuery, placed: [], folded: [], pinned: [], opened: [], hidden: [], icon: "calendar.day.timeline.left", color: nil, place: nil))
            refreshSavedRivers()
        }
        // Another day since: today's is at its head.
        for river in rivers where river.isTimeline { find(for: river) }
    }

    public func showTimeline() {
        ensureTimeline()
        openSaved(Self.timelineRiver)
    }

    /// The days found, given to the river. What is opened there that is not
    /// a day — a link followed, a note made — has no place among them: it
    /// goes to Home, and Back comes back.
    func findDays(for river: River) {
        river.elsewhere = { [weak self] card in
            guard let self else { return }
            self.goHome()
            self.river.open(card, after: nil)
        }
        let found = try? engine.runQuery(body: Self.limited(Self.timelineQuery, to: 100_000), this: nil)
        river.take(days: (found?.pages ?? []).compactMap { Timeline.day(of: $0.path) })
    }
}

/// Under a day: a thin line before the next one, and how many days are between, if any are.
struct DayGap: View {
    let days: Int

    var body: some View {
        HStack(spacing: 10) {
            line
            if days > 0 {
                Text(Timeline.said(gap: days)).font(TextSettings.font(11.5, role: .label)).foregroundStyle(Color.inkFaint).fixedSize()
                line
            }
        }
        .frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(days > 0 ? "\(Timeline.said(gap: days)) with nothing written" : "")
        .accessibilityHidden(days == 0)
    }

    private var line: some View { Rectangle().fill(Color.inkRule).frame(height: 1) }
}

/// Over today: the days after it that have something in them, shown or put away.
struct UpcomingDays: View {
    let store: GraphStore
    let river: River

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.28)) { river.showsUpcoming.toggle(); store.find(for: river) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(river.showsUpcoming ? 90 : 0))
                Text("Upcoming").fontWeight(.medium)
                Text("\(river.upcoming)").monospacedDigit().foregroundStyle(Color.inkFaint)
                Spacer(minLength: 0)
            }
            .font(TextSettings.font(12.5, role: .label))
            .foregroundStyle(Color.inkSecondary)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(river.showsUpcoming ? "Shown" : "Hidden")
    }
}

// MARK: Drawn

extension GraphStore {
    /// A day of the timeline, as a card in Home.
    func openInHome(_ card: Card) {
        withAnimation(.snappy(duration: 0.28)) {
            leaving()
            goHome()
            river.open(Card(path: card.path, title: card.title), after: nil)
            rememberRivers()
        }
    }
}

extension River {
    /// Where a day stands as the timeline is scrolled: the one across the top names the month.
    func sawDay(_ card: Card, at frame: CGRect, top: CGFloat = 0) {
        guard isTimeline, !atTop, frame.minY <= top + 24, frame.maxY > top + 24 else { return }
        read(Timeline.day(of: card.path))
    }

    /// How far the timeline is scrolled: at its very top, where nothing is across it yet, the first day is the one read.
    func scrolledTo(_ y: CGFloat) {
        guard isTimeline else { return }
        atTop = y < 24
        if atTop { read(found.first.flatMap { Timeline.day(of: $0.path) }) }
    }

    /// Said once the days are laid out, not while they are: a view put up in the
    /// same moment — the month, as the title goes — would else miss it.
    private func read(_ day: String?) {
        guard readingDay != day else { return }
        readingDay = day
        DispatchQueue.main.async { [weak self] in
            guard let self, self.topDay != self.readingDay else { return }
            self.topDay = self.readingDay
        }
    }

    /// Whether a day is the one across the top, or beside it: near enough to be slid to.
    func isNear(_ id: Card.ID) -> Bool {
        guard let topDay, let here = found.firstIndex(where: { $0.path == Timeline.path(of: topDay) }), let there = found.firstIndex(where: { $0.id == id }) else { return false }
        return abs(here - there) <= 1
    }

    /// The day the calendar opens at: the one being read in the timeline; elsewhere, today.
    var calendarDay: Date? { isTimeline ? topDay.flatMap(Days.date) : nil }
}

/// A day's name in the timeline, and whether it is today.
struct DayHeading: View {
    let day: String
    let font: Font

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Timeline.heading(day)).font(font).foregroundStyle(Color.inkText).lineLimit(1)
            if day == Days.name(Date()) {
                Text("Today").font(TextSettings.font(12.5, weight: .medium, role: .label)).foregroundStyle(Color.inkAccent).fixedSize()
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The paper a card is on, with its edge and its shadow — and for a day of the timeline, none.
struct CardFrame: ViewModifier {
    let isFolded: Bool
    let isSelected: Bool
    var isBare = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Measures.cardRadius, style: .continuous)
        content
            .background(shape.fill(isBare ? Color.clear : isFolded ? Color.inkPaper : Color.inkCard))
            .overlay(shape.strokeBorder(isBare ? Color.clear : isSelected ? Color.inkAccent.opacity(0.5) : Color.inkRule, lineWidth: 1))
            .shadow(color: .black.opacity(isBare ? 0 : isFolded ? 0.02 : 0.045), radius: isBare ? 0 : isFolded ? 4 : 10, y: isBare ? 0 : isFolded ? 1 : 3)
    }
}

/// The room under a card before the next: nothing in it — or, under a day, the line between days.
struct RoomUnder: ViewModifier {
    let card: Card
    let river: River

    func body(content: Content) -> some View {
        if river.isTimeline {
            VStack(spacing: 0) {
                content
                if let gap = river.gaps[card.id], river.found.last?.id != card.id {
                    DayGap(days: gap).padding(.leading, DayGap.inset).padding(.trailing, Measures.cardTrailing)
                }
            }
        } else {
            content.padding(.bottom, card.folded ? Measures.foldedGap : Measures.cardGap)
        }
    }
}

extension DayGap {
    /// Where the line starts: where a day's words do.
    static var inset: CGFloat {
        #if os(macOS)
        Measures.margin
        #else
        16
        #endif
    }
}

#if os(macOS)
/// Over the days, staying as they are scrolled: the month being read — clicked,
/// the calendar, to go to another day — and the way back to today.
struct TimelineMonth: View {
    let store: GraphStore
    let river: River
    @State private var choosing = false

    var body: some View {
        let today = Days.name(Date())
        HStack(spacing: 6) {
            Button { choosing = true } label: {
                HStack(spacing: 5) {
                    Text(Timeline.month(river.topDay ?? today)).font(TextSettings.font(13, weight: .semibold, role: .label)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Color.inkSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to a Date (⇧⌘D)")
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                CalendarPopover(store: store, from: river.calendarDay) { title in
                    choosing = false
                    withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: river.selected) }
                }
            }
            Spacer()
            if let top = river.topDay, top != today {
                Button("Today") { withAnimation(.snappy(duration: 0.28)) { store.open(name: today, after: river.selected) } }
                    .buttonStyle(.plain)
                    .font(TextSettings.font(13, weight: .medium, role: .label))
                    .foregroundStyle(Color.inkAccent)
                    .help("Back to Today (⌘D)")
            }
        }
        .padding(.leading, Measures.margin)
        .padding(.trailing, Measures.cardTrailing)
        .frame(height: 34)
        .padding(.horizontal, Measures.riverSides)
        .frame(maxWidth: Measures.cardMaxWidth + 2 * Measures.riverSides)
        .frame(maxWidth: .infinity)
        .background(Color.inkPage)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.inkRule).frame(height: 1).opacity(0.6) }
    }
}
#endif

#if os(iOS)
/// The month being read in the timeline: tapped, the calendar, to go to another
/// day — and, gone from today, the way back. At the top it stands in the river's
/// title; over the days, on glass, beside the river's icon.
struct PhoneMonth: View {
    let store: GraphStore
    let river: River
    var overDays = false
    @State private var choosing = false

    var body: some View {
        let today = Days.name(Date())
        HStack(spacing: 8) {
            Button { choosing = true } label: {
                HStack(spacing: 5) {
                    Text(Timeline.month(river.topDay ?? today)).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color.inkSecondary)
                .padding(.horizontal, overDays ? 14 : 4)
                .frame(height: 40)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(MonthGlass(on: overDays))
            .accessibilityHint("Goes to a date")
            if overDays {
                Spacer(minLength: 0)
                if let top = river.topDay, top != today {
                    Button { withAnimation(.snappy(duration: 0.28)) { store.open(name: today, after: river.selected) } } label: {
                        Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(Color.inkAccent)
                            .padding(.horizontal, 14).frame(height: 40).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(MonthGlass(on: true))
                }
            }
        }
        .fullScreenCover(isPresented: $choosing) {
            BottomCard {
                CalendarPopover(store: store, from: river.calendarDay) { title in
                    choosing = false
                    withAnimation(.snappy(duration: 0.28)) { store.open(name: title, after: river.selected) }
                }
            }
        }
    }
}

private struct MonthGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.glassEffect(.regular.interactive(), in: .capsule) } else { content }
    }
}
#endif
