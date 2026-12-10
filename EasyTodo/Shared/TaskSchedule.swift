import Foundation

enum ScheduleBucket: Equatable {
    case today, evening, tomorrow, someday, clear
    case date(Date)

    func day(now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .today, .evening: return calendar.startOfDay(for: now)
        case .tomorrow: return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        case .date(let day): return calendar.startOfDay(for: day)
        case .someday, .clear: return nil
        }
    }

    var title: String {
        switch self {
        case .today: return "今天"
        case .evening: return "今晚"
        case .tomorrow: return "明天"
        case .someday: return "某天"
        case .clear: return "日程"
        case .date(let day): return TaskSchedule.dateLabel(day)
        }
    }
}

enum ScheduleEdit {
    case day(ScheduleBucket), reminder(Date?), deadline(Date?)
}

/// A draft can keep a relative day until it is saved. The persisted model continues to
/// use absolute instants; date boundaries and reminder wall times use the user's calendar.
struct TaskSchedule: Equatable {
    var day: ScheduleBucket = .clear
    var reminder: Date?
    var deadline: Date?

    init(day: ScheduleBucket = .clear) { self.day = day }

    init(_ item: Item, now: Date = .now, calendar: Calendar = .current) {
        if item.isSomeday {
            day = .someday
        } else if let start = item.startDate {
            if calendar.isDate(start, inSameDayAs: now) {
                day = item.isEvening ? .evening : .today
            } else { day = .date(start) }
        }
        reminder = item.reminder
        deadline = item.deadline
    }

    static func dateLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "M月d日" : "y年M月d日"
        return formatter.string(from: date)
    }

    var summary: String {
        guard let reminder else { return day.title }
        let clock = Calendar.current.dateComponents([.hour, .minute], from: reminder)
        return day.title + String(format: " • %02d:%02d", clock.hour ?? 0, clock.minute ?? 0)
    }

    static func initialReminder(on date: Date, now: Date = .now, calendar: Calendar = .current) -> Date {
        if calendar.isDate(date, inSameDayAs: now),
           let nextHour = calendar.dateInterval(of: .hour, for: now)?.end {
            if calendar.isDate(nextHour, inSameDayAs: date) { return nextHour }
            return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: date) ?? now
        }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
    }

    static func time(_ clock: Date, on day: Date, calendar: Calendar) -> Date? {
        let parts = calendar.dateComponents([.hour, .minute], from: clock)
        guard let hour = parts.hour, let minute = parts.minute,
              let result = calendar.nextDate(after: calendar.startOfDay(for: day).addingTimeInterval(-1),
                                             matching: DateComponents(hour: hour, minute: minute, second: 0),
                                             matchingPolicy: .nextTimePreservingSmallerComponents,
                                             repeatedTimePolicy: .first),
              calendar.isDate(result, inSameDayAs: day) else { return nil }
        return result
    }

    mutating func update(_ edit: ScheduleEdit, now: Date = .now, calendar: Calendar = .current) {
        switch edit {
        case .day(let newDay):
            day = newDay
            if let clock = reminder {
                reminder = newDay.day(now: now, calendar: calendar).flatMap { Self.time(clock, on: $0, calendar: calendar) }
            }
        case .reminder(let clock):
            guard let clock else { reminder = nil; return }
            let date: Date
            if let scheduled = day.day(now: now, calendar: calendar) {
                date = scheduled
            } else {
                // A time by itself needs a day; retain an imported reminder's day when available.
                date = reminder ?? now
                day = calendar.isDate(date, inSameDayAs: now) ? .today : .date(date)
            }
            reminder = Self.time(clock, on: date, calendar: calendar)
        case .deadline(let date):
            deadline = date.map { calendar.startOfDay(for: $0) }
        }
    }

    func applyDay(to item: Item, now: Date, calendar: Calendar) {
        let start = day.day(now: now, calendar: calendar)
        item.startDate = start
        item.isEvening = day == .evening
        item.isSomeday = day == .someday
        item.reminder = start.flatMap { day in reminder.flatMap { Self.time($0, on: day, calendar: calendar) } }
    }

    func applyToNewItem(_ item: Item, now: Date = .now, calendar: Calendar = .current) {
        applyDay(to: item, now: now, calendar: calendar)
        item.deadline = deadline
    }
}

struct ScheduleMonth {
    let start: Date
    let calendar: Calendar

    init(containing date: Date, calendar: Calendar) {
        self.calendar = calendar
        start = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    func offset(_ months: Int) -> Self {
        Self(containing: calendar.date(byAdding: .month, value: months, to: start) ?? start, calendar: calendar)
    }

    var weekdays: [String] {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return (0..<7).map { names[(calendar.firstWeekday - 1 + $0) % 7] }
    }

    var days: [Date?] {
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: start)?.count ?? 0
        return Array(repeating: nil, count: leading) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}
