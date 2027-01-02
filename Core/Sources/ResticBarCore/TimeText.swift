import Foundation

/// Times, durations and sizes in the menu's words. English, with the clock as the locale has it. The time now, the
/// calendar and the locale are passed in.
public enum TimeText {
    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// A time's clock as the locale has it: "3:00 PM", or "15:00" where the locale's hours run to 23.
    public static func clock(_ date: Date, calendar: Calendar, locale: Locale) -> String { clockFormatter(calendar, locale).string(from: date) }

    fileprivate static func clockFormatter(_ calendar: Calendar, _ locale: Locale) -> DateFormatter {
        let formatter = plainFormatter(calendar, locale)
        // The locale's own form for hour and minute: "j" is the hour as the locale counts it.
        formatter.setLocalizedDateFormatFromTemplate("jm")
        return formatter
    }

    fileprivate static func fullFormatter(_ calendar: Calendar, _ locale: Locale) -> DateFormatter {
        let formatter = plainFormatter(calendar, locale)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }

    private static func plainFormatter(_ calendar: Calendar, _ locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        return formatter
    }

    /// "today at 3:00 PM", "yesterday at 3:00 PM", "Sunday at 8:34 AM" for two to six days before, else the whole date.
    public static func time(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let parts = calendar.dateComponents([.weekday], from: date)
        let clock = TimeText.clock(date, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? Int.max
        switch days {
        case 0: return "today at \(clock)"
        case 1: return "yesterday at \(clock)"
        case 2...6: return "\(weekdays[((parts.weekday ?? 1) - 1) % 7]) at \(clock)"
        default: return full(date, calendar: calendar, locale: locale)
        }
    }

    /// A time ahead: "today at 3:00 PM", "tomorrow at 3:00 PM", "Thursday at 3:00 PM" for two to six days ahead, else the whole date.
    public static func until(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let parts = calendar.dateComponents([.weekday], from: date)
        let clock = TimeText.clock(date, calendar: calendar, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? Int.max
        switch days {
        case 0: return "today at \(clock)"
        case 1: return "tomorrow at \(clock)"
        case 2...6: return "\(weekdays[((parts.weekday ?? 1) - 1) % 7]) at \(clock)"
        default: return full(date, calendar: calendar, locale: locale)
        }
    }

    /// A whole date and its time as the locale writes them: "Jan 5, 2026 at 3:00 PM", or "5 Jan 2026 at 15:00".
    public static func full(_ date: Date, calendar: Calendar, locale: Locale) -> String { fullFormatter(calendar, locale).string(from: date) }

    /// restic's seconds remaining, as "about 3 minutes left".
    public static func timeLeft(seconds: Int) -> String {
        if seconds < 60 { return "less than a minute left" }
        if seconds < 3600 {
            let minutes = (seconds + 59) / 60
            return minutes == 1 ? "about 1 minute left" : "about \(minutes) minutes left"
        }
        return "about \(seconds / 3600) h \(seconds % 3600 / 60) min left"
    }

    /// A number of bytes, as "1.2 GB". 1 GB is 1000 MB, as Finder counts.
    public static func size(_ bytes: Int) -> String {
        if bytes < 1000 { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
        var value = Double(bytes)
        var unit = 0
        let units = ["KB", "MB", "GB", "TB"]
        // 999.95 would be printed as "1000.0": it belongs to the next unit.
        repeat {
            value /= 1000
            unit += 1
        } while value >= 999.95 && unit < units.count
        return String(format: "%.1f %@", value, units[unit - 1])
    }

    /// A file's size in a list, in the form that Finder's list has: "31 KB", "1.3 MB", "1.23 GB", and "Zero bytes".
    public static func fileSize(_ bytes: Int) -> String {
        bytes == 0 ? "Zero bytes" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// restic's share done, from 0 to 1, as a whole percentage, rounded down. 0.29 is 29, though 0.29 * 100 is a hair less.
    public static func percent(_ share: Double) -> Int {
        guard share.isFinite else { return 0 }
        return Int(min(100, max(0, share * 100 + 0.000001)))
    }

    /// "2026-01-05 15:04", in the zone given. For logs, lists and messages: it doesn't follow the locale.
    public static func stamp(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// The dates in a list, in the form that Finder's list has: "Today at 3:00 PM", "Yesterday at 3:00 PM", else the whole date. They
/// are made when a row is drawn, with one formatter of each kind for a whole list.
public final class ListDates {
    private let calendar: Calendar
    private let clock: DateFormatter, full: DateFormatter

    public init(calendar: Calendar, locale: Locale) {
        self.calendar = calendar
        clock = TimeText.clockFormatter(calendar, locale)
        full = TimeText.fullFormatter(calendar, locale)
    }

    public func text(_ date: Date, now: Date) -> String {
        // By the calendar's days: one can have 23 hours, and begin at one o'clock.
        for (days, word) in [(0, "Today"), (-1, "Yesterday"), (1, "Tomorrow")] {
            if let day = calendar.date(byAdding: .day, value: days, to: now), calendar.isDate(date, inSameDayAs: day) { return word + " at " + clock.string(from: date) }
        }
        return full.string(from: date)
    }
}
