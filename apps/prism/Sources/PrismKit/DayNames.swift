import Foundation

/// What days, weeks and times are called where Prism lists them.
public enum DayNames {
    nonisolated(unsafe) private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMdyyyy")
        return formatter
    }()

    nonisolated(unsafe) private static let rangeFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateTemplate = "MMMd"
        return formatter
    }()

    /// A day as its note is listed: `Saturday, December 5, 2026`.
    public static func title(_ day: Day) -> String { dayFormatter.string(from: day.date ?? Date()) }

    /// A week by its days: `Nov 30 – Dec 6`.
    public static func weekRange(_ week: Week) -> String {
        guard let monday = week.monday?.date, let sunday = week.sunday?.date else { return week.description }
        return rangeFormatter.string(from: monday, to: sunday)
    }

    /// How long ago: `now`, `5m`, `3h`, `2d`, then the date.
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        case ..<(7 * 86_400): return "\(Int(seconds / 86_400))d"
        default:
            let formatter = DateFormatter()
            let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdyyyy")
            return formatter.string(from: date)
        }
    }

    /// A day by how far it is from today: `3d`, `in 5d`, `2w`, `5mo`, `2y`.
    public static func distance(days: Int) -> String {
        let n = abs(days)
        let amount = n < 14 ? "\(n)d" : n < 60 ? "\(n / 7)w" : n < 365 ? "\(n / 30)mo" : "\(n / 365)y"
        return days < 0 ? amount : "in " + amount
    }
}
