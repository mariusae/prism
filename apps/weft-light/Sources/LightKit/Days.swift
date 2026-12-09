import Foundation

/// Days as the graph keeps them: `daily/YYYY-MM-DD.md`, named by their
/// date, and as people say them.
public enum Days {
    private static let calendar = Calendar(identifier: .gregorian)

    private static let fileName: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Where a day's note is kept.
    public static func path(of date: Date) -> String {
        "daily/" + fileName.string(from: date) + ".md"
    }

    /// The day a path is the note of, if it is a day's.
    public static func date(of path: String) -> Date? {
        guard path.hasPrefix("daily/"), path.hasSuffix(".md") else { return nil }
        return fileName.date(from: String(path.dropFirst(6).dropLast(3)))
    }

    public static var today: String { path(of: Date()) }

    /// A day as it heads its card: its weekday and date, the year only
    /// when it is not this one's.
    public static func title(of date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        let thisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(thisYear ? "EEEEMMMMd" : "EEEEMMMMdyyyy")
        return formatter.string(from: date)
    }

    /// What a day is called near today — "Today", "Yesterday" — or nil.
    public static func nearName(of date: Date, now: Date = Date()) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return nil
    }
}
