import Foundation

/// A set's schedule as the settings window offers it. launchd's own form can say more: that is `other`, and it stays as it is
/// until something else is picked.
public enum ScheduleChoice: Equatable {
    case hourly(minute: Int)
    /// Every so many hours, all through the day. The hour is the first start of the day.
    case everyHours(Int, hour: Int, minute: Int)
    case daily(hour: Int, minute: Int)
    /// No clock starts the set.
    case none
    case other

    /// The steps that fit a day, so that the starts are as far apart over midnight.
    public static let steps = [2, 3, 4, 6, 8, 12]

    public init(_ schedule: [Settings.ScheduleEntry]) {
        guard !schedule.isEmpty else { self = .none; return }
        self = .other
        // A day, a weekday or a month in it is more than the window offers.
        guard schedule.allSatisfy({ $0.day == nil && $0.weekday == nil && $0.month == nil }), let minute = schedule[0].minute,
              schedule.allSatisfy({ $0.minute == minute }) else { return }
        let hours = schedule.compactMap { $0.hour }.sorted()
        if schedule.count == 1 {
            self = hours.first.map { .daily(hour: $0, minute: minute) } ?? .hourly(minute: minute)
            return
        }
        guard hours.count == schedule.count else { return }
        let step = 24 / hours.count
        if ScheduleChoice.steps.contains(step), hours == ScheduleChoice.starts(step, from: hours[0]) {
            self = .everyHours(step, hour: hours[0], minute: minute)
        }
    }

    /// The hours of a day with a start, from any of them.
    private static func starts(_ step: Int, from hour: Int) -> [Int] {
        stride(from: 0, to: 24, by: step).map { (hour + $0) % 24 }.sorted()
    }

    /// nil for what the window can't choose.
    public var entries: [Settings.ScheduleEntry]? {
        switch self {
        case .hourly(let minute): return [Settings.ScheduleEntry(minute: minute)]
        case .everyHours(let step, let hour, let minute):
            return ScheduleChoice.starts(step, from: hour).map { Settings.ScheduleEntry(minute: minute, hour: $0) }
        case .daily(let hour, let minute): return [Settings.ScheduleEntry(minute: minute, hour: hour)]
        case .none, .other: return nil
        }
    }

    /// How many hours are between two starts, from 1 to 24. nil for what the window can't choose.
    public var step: Int? {
        switch self {
        case .hourly: return 1
        case .everyHours(let step, _, _): return step
        case .daily: return 24
        case .none, .other: return nil
        }
    }

    /// The first start of the day. An hourly one has none of its own.
    public var start: (hour: Int, minute: Int)? {
        switch self {
        case .hourly(let minute): return (0, minute)
        case .everyHours(_, let hour, let minute), .daily(let hour, let minute): return (hour, minute)
        case .none, .other: return nil
        }
    }

    public init(step: Int, hour: Int, minute: Int) {
        switch step {
        case 1: self = .hourly(minute: minute)
        case 24: self = .daily(hour: hour, minute: minute)
        default: self = .everyHours(step, hour: hour % step, minute: minute)
        }
    }

    /// Every step the window offers.
    public static let allSteps = [1] + steps + [24]

    /// A step as an item of a menu: "Every Hour", "Every 4 Hours", "Every Day".
    public static func title(ofStep step: Int) -> String {
        step == 1 ? "Every Hour" : step == 24 ? "Every Day" : "Every \(step) Hours"
    }

    /// "Every hour", "Every 4 hours, from 12:00 AM", "Every day at 12:30 PM".
    public func words(locale: Locale) -> String {
        switch self {
        case .hourly(0): return "Every hour"
        case .hourly(let minute): return "Every hour, \(minute) \(minute == 1 ? "minute" : "minutes") past"
        case .everyHours(let step, let hour, let minute): return "Every \(step) hours, from \(ScheduleChoice.clock(hour % step, minute, locale))"
        case .daily(let hour, let minute): return "Every day at \(ScheduleChoice.clock(hour, minute, locale))"
        case .none: return "No schedule"
        case .other: return "A schedule of its own"
        }
    }

    private static func clock(_ hour: Int, _ minute: Int, _ locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return TimeText.clock(Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60)), calendar: calendar, locale: locale)
    }

    /// What a minute's field may hold while it is typed into: two digits, up to 59.
    public static func minute(typed: String) -> String {
        let digits = String(typed.filter { ("0"..."9").contains($0) }.prefix(2))
        return Int(digits).map { $0 > 59 } == true ? "59" : digits
    }
}
