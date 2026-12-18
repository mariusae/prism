import SwiftUI

extension Timeline {
    /// A stretch of the bar beside the timeline: a month, with the days in it
    /// that are shown; or months with nothing in them, folded to a line.
    enum Stretch: Equatable {
        case month(year: Int, month: Int, days: [String])
        case fold(months: Int)

        /// How tall it stands, against a month's one.
        var weight: CGFloat {
            if case .fold = self { return 0.6 }
            return 1
        }
    }

    /// So many empty months together, or more, are folded; fewer stand, empty.
    static let foldFrom = 3

    /// The months the days shown are in, from the first to the last, in order.
    static func stretches(days: some Sequence<String>) -> [Stretch] {
        var byMonth: [Int: [String]] = [:]
        for day in days {
            // "2026-12-13": its year and month, as a number that sorts as they do.
            let parts = day.split(separator: "-")
            guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else { continue }
            byMonth[year * 12 + month - 1, default: []].append(day)
        }
        guard let first = byMonth.keys.min(), let last = byMonth.keys.max() else { return [] }
        var stretches: [Stretch] = []
        var empty: [Int] = []
        func endEmpty() {
            if empty.count >= foldFrom { stretches.append(.fold(months: empty.count)) } else {
                stretches += empty.map { .month(year: $0 / 12, month: $0 % 12 + 1, days: []) }
            }
            empty = []
        }
        for key in first...last {
            guard let days = byMonth[key] else { empty.append(key); continue }
            endEmpty()
            stretches.append(.month(year: key / 12, month: key % 12 + 1, days: days.sorted()))
        }
        return stretches
    }

    /// The stretches laid down a bar so tall: where each starts, and how tall it is.
    static func bands(_ stretches: [Stretch], height: CGFloat) -> [(top: CGFloat, height: CGFloat)] {
        let whole = stretches.reduce(0) { $0 + $1.weight }
        guard whole > 0 else { return [] }
        let unit = height / whole
        var top: CGFloat = 0
        return stretches.map { stretch in
            defer { top += stretch.weight * unit }
            return (top, stretch.weight * unit)
        }
    }

    /// The day at a height on the bar: in a month, as far into its days as the
    /// point is into the month; on a fold, none.
    static func day(at y: CGFloat, in stretches: [Stretch], height: CGFloat) -> String? {
        let bands = bands(stretches, height: height)
        guard let index = bands.lastIndex(where: { $0.top <= y }) ?? (bands.isEmpty ? nil : 0) else { return nil }
        guard case .month(_, _, let days) = stretches[index], !days.isEmpty else {
            // An empty month stands for the nearest day before it.
            return stretches[..<index].reversed().lazy.compactMap { if case .month(_, _, let days) = $0 { days.last } else { nil } }.first
        }
        let into = (y - bands[index].top) / max(bands[index].height, 1)
        return days[min(max(Int(into * CGFloat(days.count)), 0), days.count - 1)]
    }

    /// Where a day stands on the bar.
    static func y(of day: String, in stretches: [Stretch], height: CGFloat) -> CGFloat? {
        let bands = bands(stretches, height: height)
        for (index, stretch) in stretches.enumerated() {
            guard case .month(_, _, let days) = stretch, let at = days.firstIndex(of: day) else { continue }
            return bands[index].top + (CGFloat(at) + 0.5) / CGFloat(days.count) * bands[index].height
        }
        return nil
    }

    /// A month as the bar says it, while it is held: "Dec 2026 · 17 days".
    static func said(_ stretch: Stretch) -> String {
        guard case .month(let year, let month, let days) = stretch else { return "" }
        let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        let count = days.count
        return "\(date.formatted(.dateTime.month(.abbreviated).year())) · \(count == 0 ? "nothing" : "\(count) day\(count == 1 ? "" : "s")")"
    }
}

extension River {
    /// Scrolled to a day, as the bar beside the timeline is dragged: chosen, no card is.
    func scrub(to day: String) {
        guard let card = found.first(where: { $0.path == Timeline.path(of: day) }) else { return }
        scrubbing = true
        scrollTarget = (card.id, (scrollTarget?.tick ?? 0) + 1)
    }
}

/// Beside the timeline, at its right edge: every month there is something
/// written in, each as wide as the days written in it, long empty stretches
/// folded to a dashed line, and where the timeline is read. Dragged along,
/// the timeline goes with it; the month under the finger is said beside it.
struct TimeScrubber: View {
    let river: River
    /// Whether it is being held: the phone keeps it in sight till it is let go.
    @Binding var holding: Bool
    // WEFT_SCRUB_HELD=2024-07-16, for the snapshots: drawn as if held at that day.
    @State private var held: String? = ProcessInfo.processInfo.environment["WEFT_SCRUB_HELD"]
    @State private var hovering = ProcessInfo.processInfo.environment["WEFT_SCRUB_HELD"] != nil

    static let width: CGFloat = 40
    private static let barWidth: CGFloat = 30

    var body: some View {
        let stretches = Timeline.stretches(days: river.found.compactMap { Timeline.day(of: $0.path) })
        GeometryReader { geometry in
            let height = geometry.size.height
            let bands = Timeline.bands(stretches, height: height)
            let reading = held ?? river.topDay
            ZStack(alignment: .topTrailing) {
                Canvas { context, size in
                    for (stretch, band) in zip(stretches, bands) {
                        switch stretch {
                        case .fold:
                            var line = Path()
                            line.move(to: CGPoint(x: size.width - Self.barWidth - 4, y: band.top + band.height / 2))
                            line.addLine(to: CGPoint(x: size.width, y: band.top + band.height / 2))
                            context.stroke(line, with: .color(Color.inkFaint), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        case .month(_, _, let days):
                            let share = min(CGFloat(days.count) / 31, 1)
                            let width = max(3, (Self.barWidth * share).rounded())
                            let rect = CGRect(x: size.width - width, y: band.top + 0.75, width: width, height: max(band.height - 1.5, 1.5))
                            context.fill(Path(roundedRect: rect, cornerRadius: min(2, rect.height / 2)), with: .color(Color.inkSecondary.opacity(days.isEmpty ? 0.12 : 0.3 + 0.5 * share)))
                        }
                    }
                }
                // Each year where it begins, while the bar is in hand.
                if hovering || held != nil {
                    ForEach(Array(yearStarts(stretches, bands)), id: \.year) { start in
                        Text(String(start.year)).font(TextSettings.font(10.5, weight: .medium, role: .label)).monospacedDigit()
                            .foregroundStyle(Color.inkSecondary)
                            .fixedSize()
                            .position(x: -16, y: start.y + 6)
                    }
                    .transition(.opacity)
                }
                // Where the timeline is read.
                if let reading, let y = Timeline.y(of: reading, in: stretches, height: height) {
                    Capsule().fill(Color.inkAccent).frame(width: Self.barWidth + 10, height: 3)
                        .position(x: geometry.size.width - (Self.barWidth + 10) / 2 + 2, y: y)
                    if let held, let index = month(of: held, in: stretches) {
                        Text(Timeline.said(stretches[index]))
                            .font(TextSettings.font(12.5, weight: .medium, role: .label)).monospacedDigit()
                            .foregroundStyle(Color.inkText)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Color.inkCard).shadow(color: .black.opacity(0.12), radius: 6, y: 2))
                            .overlay(Capsule().strokeBorder(Color.inkRule, lineWidth: 1))
                            .fixedSize()
                            .position(x: -78, y: y)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard let day = Timeline.day(at: min(max(drag.location.y, 0), height - 0.5), in: stretches, height: height) else { return }
                if !holding { holding = true }
                guard day != held else { return }
                held = day
                river.scrub(to: day)
            }.onEnded { _ in
                // Gone to once more, now it is let go: the last of the days passed lands where it should.
                if let held { river.scrub(to: held) }
                withAnimation(.easeOut(duration: 0.2)) { held = nil }
                holding = false
                river.scrubbing = false
            })
            #if os(iOS)
            .sensoryFeedback(.selection, trigger: held.flatMap { month(of: $0, in: stretches) })
            #endif
        }
        .frame(width: Self.width)
        #if os(macOS)
        .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        #endif
        .accessibilityElement()
        .accessibilityLabel("Time")
        .accessibilityValue(river.topDay.map(Timeline.month) ?? "")
        .accessibilityAdjustableAction { direction in
            // A month on or back: its first day shown.
            let months = stretches.compactMap { if case .month(_, _, let days) = $0, let first = days.first { first } else { nil } }
            let here = river.topDay.flatMap { top in months.lastIndex { $0 <= top } } ?? months.count - 1
            let to = direction == .increment ? here + 1 : here - 1
            if months.indices.contains(to) { river.scrub(to: months[to]); river.scrubbing = false }
        }
    }

    private func month(of day: String, in stretches: [Timeline.Stretch]) -> Int? {
        stretches.firstIndex { if case .month(_, _, let days) = $0 { days.contains(day) } else { false } }
    }

    private func yearStarts(_ stretches: [Timeline.Stretch], _ bands: [(top: CGFloat, height: CGFloat)]) -> [(year: Int, y: CGFloat)] {
        var starts: [(year: Int, y: CGFloat)] = []
        for (stretch, band) in zip(stretches, bands) {
            guard case .month(let year, _, _) = stretch, starts.last?.year != year else { continue }
            starts.append((year, band.top))
        }
        return starts
    }
}
