import Foundation
import SwiftData

@main @MainActor
struct ScheduleChecks {
    struct Failure: Error { let message: String }
    static func check(_ predicate: Bool, _ message: String) throws {
        if !predicate { throw Failure(message: message) }
    }
    static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        func instant(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: minute))!
        }
        let now = instant(2028, 12, 31, 23, 45)
        let december = ScheduleMonth(containing: now, calendar: calendar)
        let january = december.offset(1)
        try check(january.start == instant(2029, 1, 1) && january.offset(-1).start == december.start, "December/January navigation")
        let february = ScheduleMonth(containing: instant(2028, 2, 29, 21), calendar: calendar)
        try check(february.days.compactMap { $0 }.count == 29 && february.days.first! == nil &&
                  february.days[1] == instant(2028, 2, 1), "Leap month & system first weekday")
        let afternoon = instant(2028, 12, 10, 15, 25)
        try check(TaskSchedule.initialReminder(on: afternoon, now: afternoon, calendar: calendar) == instant(2028, 12, 10, 16),
                  "Today's reminder defaults to the next whole hour")
        try check(TaskSchedule.initialReminder(on: now, now: now, calendar: calendar) == instant(2028, 12, 31, 23, 59),
                  "Late-night reminder must remain on the selected day")
        let a = try store(), b = try store()
        let item = try ItemActions.add(title: "Calendar fixture", parent: nil, context: a.mainContext)
        let deadline = instant(2029, 2, 3)
        func edit(_ choice: ScheduleEdit) throws {
            try ItemActions.updateSchedule(item, edit: choice, context: a.mainContext, now: now, calendar: calendar)
        }
        try edit(.reminder(instant(2028, 1, 1, 16, 30)))
        try check(item.startDate == instant(2028, 12, 31) && item.reminder == instant(2028, 12, 31, 16, 30),
                  "A reminder chosen on an unscheduled item should anchor to today")
        try edit(.deadline(deadline))
        try edit(.day(.evening))
        try edit(.reminder(instant(2028, 1, 1, 16, 30)))
        try check(item.isEvening && item.startDate == instant(2028, 12, 31) &&
                  item.reminder == instant(2028, 12, 31, 16, 30), "Tonight and reminder in user's timezone")
        try edit(.day(.date(instant(2029, 1, 2, 19))))
        try check(item.startDate == instant(2029, 1, 2) && !item.isEvening && !item.isSomeday &&
                  item.reminder == instant(2029, 1, 2, 16, 30) && item.deadline == deadline, "Rescheduling preserves clock and deadline")
        try edit(.day(.tomorrow))
        try check(item.startDate == instant(2029, 1, 1), "Relative tomorrow crosses year")
        let snapshot = try SnapshotCodec.make(context: a.mainContext)
        let wire = SnapshotCodec.decode(SnapshotCodec.encode(snapshot)!)!
        _ = SnapshotMerger.apply(wire, context: b.mainContext)
        let other = try b.mainContext.fetch(FetchDescriptor<Item>()).first!
        try check(other.startDate == item.startDate && other.reminder == item.reminder && other.deadline == deadline, "Date/reminder/deadline sync")
        let oldTime = item.modifiedAt
        try edit(.day(.someday))
        try check(item.isSomeday && item.startDate == nil && item.reminder == nil && item.deadline == deadline && item.modifiedAt > oldTime,
                  "Someday reset should keep deadline")
        try edit(.day(.clear))
        try check(!item.isSomeday && !item.isEvening && item.deadline == deadline, "Clearing schedule must not clear deadline")
        try edit(.deadline(nil))
        try check(item.deadline == nil, "Clear deadline independently")
        var state = TaskSchedule()
        state.update(.day(.date(instant(2029, 3, 11))), now: now, calendar: calendar)
        state.update(.reminder(instant(2029, 3, 10, 2, 30)), now: now, calendar: calendar)
        try check(state.reminder == instant(2029, 3, 11, 3, 30),
                  "Spring-forward must retain minutes and select the next available hour")
        let local = Calendar.current
        let chosen = local.date(from: DateComponents(year: 2030, month: 2, day: 21, hour: 13))!
        var draft = Draft(target: .smart(.inbox))
        draft.title = "Selected from calendar"
        draft.schedule.update(.day(.date(chosen)), calendar: local)
        draft.schedule.update(.reminder(chosen), calendar: local)
        draft.schedule.update(.deadline(chosen.addingTimeInterval(3 * 86400)), calendar: local)
        let saved = try draft.save(in: .smart(.inbox), items: [], allTags: [], context: a.mainContext)
        try check(saved.startDate == local.startOfDay(for: chosen) && saved.reminder == chosen && saved.deadline == draft.schedule.deadline,
                  "Saving a composed task dropped its actual day, clock or deadline")
        saved.startDate = Date()
        try check(!saved.isUpcoming, "A legacy today value with a nonmidnight clock appeared in future plans")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        try check(ScheduleBucket.date(tomorrow).title == TaskSchedule.dateLabel(tomorrow),
                  "An explicit calendar selection must show its concrete date")
        print("PASS month boundaries, leap days, local calendar, reminder clock, independent deadline and sync")
    }
}
