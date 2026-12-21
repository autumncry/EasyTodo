import Foundation
import SwiftData

@main @MainActor
struct WidgetChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = calendar.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 23))!
        let tomorrow = calendar.dateInterval(of: .day, for: now)!.end
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = try ModelContainer(for: schema, configurations: [configuration])
        let context = store.mainContext
        func make(_ title: String, _ index: Double, parent: Item? = nil) -> Item {
            let item = Item(title: title, parent: parent)
            context.insert(item)
            item.sortIndex = index
            item.notes = "private note"
            return item
        }
        let project = make("Project", 0)
        project.kind = .project
        let night = make("Evening", 1)
        night.startDate = now
        night.isEvening = true
        let overdue = make("Overdue", 2, parent: project)
        overdue.deadline = calendar.date(byAdding: .day, value: -1, to: now)
        overdue.startDate = tomorrow
        let child = make("Step", 3, parent: overdue)
        child.kind = .checklist
        child.isFlagged = true
        child.startDate = now
        let future = make("Next", 4)
        future.startDate = tomorrow
        let inbox = make("Inbox", 5)
        inbox.isFlagged = true
        let done = make("Completed", 6)
        done.status = .completed
        done.completionArchived = false
        let trash = make("Trashed", 7)
        trash.deletedAt = now
        try context.save()

        func read() throws -> WidgetSnapshot {
            WidgetSnapshot(items: try ModelContext(store).fetch(FetchDescriptor<Item>()))
        }
        let snapshot = try read()
        precondition(snapshot.tasks(for: .today, at: now, calendar: calendar).map(\.id) == [overdue.id, child.id, night.id])
        precondition(snapshot.tasks(for: .inbox, at: now, calendar: calendar).map(\.id) == [future.id, inbox.id])
        precondition(snapshot.tasks(for: .flagged, at: now, calendar: calendar).map(\.id) == [child.id, inbox.id])
        precondition(snapshot.tasks(for: .today, at: tomorrow, calendar: calendar).map(\.id) == [overdue.id, child.id, future.id, night.id])
        precondition(snapshot.tasks(for: .inbox, at: tomorrow, calendar: calendar).map(\.id) == [inbox.id])
        let data = try JSONEncoder().encode(snapshot)
        let json = String(decoding: data, as: UTF8.self)
        for excluded in ["private note", "Completed", "Trashed", "Project"] {
            precondition(!json.contains(excluded))
        }
        let copy = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        precondition(copy == snapshot)
        let destination = WidgetDestination(list: .flagged, itemID: child.id)
        precondition(WidgetDestination(url: destination.url) == destination)
        precondition(WidgetDestination(url: URL(string: "easytodo://list/today/bad")!) == nil)
        precondition(WidgetDestination(url: URL(string: "easytodo://delete/today")!) == nil)
        child.status = .completed
        try context.save()
        let updated = try read()
        precondition(updated.tasks(for: .flagged, at: now, calendar: calendar).map(\.id) == [inbox.id])
        print("PASS widget task filtering, midnight rollover, ordering, privacy and navigation")
    }
}
