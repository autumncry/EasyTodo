import Foundation
import SwiftData

@main
struct ArchiveListChecks {
    enum Failure: Error { case assertion(String) }

    @MainActor static func main() throws {
        let schema = Schema([Item.self, Tag.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = try ModelContainer(for: schema, configurations: config)
        let db = store.mainContext
        func check(_ condition: Bool, _ name: String) throws {
            if !condition { throw Failure.assertion(name) }
        }
        func make(_ title: String, kind: ItemKind = .todo, parent: Item? = nil) -> Item {
            let item = Item(title: title, kind: kind, parent: parent)
            db.insert(item)
            return item
        }
        func complete(_ item: Item, archived: Bool?, source: String? = nil) {
            item.status = .completed
            item.completedAt = Date()
            item.completionArchived = archived
            item.completionSource = source
        }
        let now = Date()
        let calendar = Calendar.current
        let plain = make("Inbox without date")
        let today = make("Today")
        today.startDate = calendar.startOfDay(for: now)
        let tonight = make("This evening", kind: .checklist, parent: today)
        tonight.isEvening = true
        tonight.startDate = now
        let next = make("Upcoming")
        next.startDate = calendar.date(byAdding: .day, value: 2, to: now)
        let someday = make("Later")
        someday.isSomeday = true
        let flagged = make("Flagged project", kind: .project)
        flagged.isFlagged = true
        let area = make("Area", kind: .area)
        let project = make("Project", kind: .project, parent: area)
        let section = make("Structural heading", kind: .heading, parent: project)
        let oldDeadline = make("Overdue", parent: section)
        oldDeadline.deadline = calendar.date(byAdding: .day, value: -1, to: now)
        let fixture = [plain, today, tonight, next, someday, flagged, area, project, section, oldDeadline]
        let lists: [SmartList] = [.inbox, .today, .upcoming, .anytime, .someday, .flagged]
        func memberIDs(_ list: SmartList) -> Set<UUID> {
            Set(SmartListQuery.items(for: list, in: fixture).map(\.id))
        }
        let initial = Dictionary(uniqueKeysWithValues: lists.map { ($0, memberIDs($0)) })
        try check(initial[.today] == [today.id, oldDeadline.id] && initial[.inbox]?.contains(plain.id) == true,
                  "Original filters for today, deadline and inbox")
        try check(initial[.flagged] == [flagged.id] && initial[.someday] == [someday.id] &&
                  initial[.upcoming]?.contains(next.id) == true && initial[.anytime]?.contains(area.id) == true,
                  "Original project, area, flag, later and schedule matching")
        try check(lists.allSatisfy { !memberIDs($0).contains(section.id) }, "Heading must not become a smart-list task")
        let initialTodayIDs = SmartListQuery.todaySections(in: fixture).map { $0.rows.map(\.id) }
        try check(initialTodayIDs.count == 2 && initialTodayIDs[1] == [tonight.id], "Evening checklist classification")
        try check(SmartListQuery.badgeCount(for: .today, in: fixture) == 3, "Today badge also covers evening")

        for item in fixture { complete(item, archived: false) }
        for list in lists {
            try check(memberIDs(list) == initial[list], "Checked items vanished from \(list.title)")
            try check(SmartListQuery.badgeCount(for: list, in: fixture) == 0, "Checked items counted as open in \(list.title)")
        }
        try check(SmartListQuery.todaySections(in: fixture).map { $0.rows.map(\.id) } == initialTodayIDs,
                  "Evening row moved after checking")
        try check(SmartListQuery.completedSections(in: fixture).isEmpty, "Pending items entered completed archive")
        try check(section.activeChildren.contains { $0.id == oldDeadline.id }, "Checked child disappeared from project")
        complete(oldDeadline, archived: true, source: "今天")
        try check(!section.activeChildren.contains { $0.id == oldDeadline.id } &&
                  section.liveChildren.contains { $0.id == oldDeadline.id }, "Archiving changed model relationships")
        try check(!memberIDs(.today).contains(oldDeadline.id), "Archived item remained in Today")
        let individual = SmartListQuery.completedSections(in: fixture).flatMap(\.rows)
        try check(individual.count == 1 && individual[0].id == oldDeadline.id && individual[0].depth == 0 &&
                  individual[0].sourcePath == "今天 › Area › Project › Structural heading",
                  "Individually archived descendant lost context or exposed active ancestors")

        let legacyParent = make("Legacy parent", parent: project)
        let first = make("First archived child", parent: legacyParent)
        let second = make("Later archived child", parent: legacyParent)
        first.sortIndex = 10
        second.sortIndex = 20
        let grandchild = make("Grandchild", kind: .checklist, parent: first)
        let archivedHeading = make("Archived heading", kind: .heading, parent: project)
        let underHeading = make("Under heading", parent: archivedHeading)
        let canceled = make("Legacy canceled")
        let trash = make("Deleted completed")
        let withSource = make("Standalone with remembered source")
        let withoutSource = make("Standalone legacy")
        for item in [legacyParent, first, second, grandchild, trash, withoutSource, archivedHeading, underHeading] { complete(item, archived: nil) }
        complete(withSource, archived: true, source: "随时")
        canceled.status = .canceled
        trash.deletedAt = now
        trash.isDeleted = true
        try db.save()
        let all = try db.fetch(FetchDescriptor<Item>())
        let sections = SmartListQuery.completedSections(in: all)
        let completed = sections.first { $0.id == "completed" }!.rows
        let hierarchy = completed.filter { [legacyParent.id, first.id, second.id, grandchild.id].contains($0.id) }
        try check(hierarchy.map(\.id) == [legacyParent.id, first.id, grandchild.id, second.id] &&
                  hierarchy.map(\.depth) == [0, 1, 2, 1] && hierarchy[0].hasChildren,
                  "Completed hierarchy did not preserve siblings and nested checklists")
        try check(completed.first { $0.id == archivedHeading.id }?.hasChildren == true &&
                  completed.first { $0.id == underHeading.id }?.depth == 1,
                  "Archived heading must preserve the real task hierarchy")
        let collapsed = SmartListQuery.completedSections(in: all, collapsed: [legacyParent.id]).flatMap(\.rows)
        try check(collapsed.contains { $0.id == legacyParent.id } &&
                  !collapsed.contains { [first.id, grandchild.id, second.id].contains($0.id) },
                  "Collapse did not hide archived descendants")
        try check(sections.first { $0.id == "canceled" }?.rows.map(\.id) == [canceled.id] &&
                  !completed.contains { $0.id == canceled.id || $0.id == trash.id }, "Canceled or trashed item mislabeled")
        try check(completed.first { $0.id == withSource.id }?.sourcePath == "随时" &&
                  completed.first { $0.id == withoutSource.id }?.sourcePath == "收件箱",
                  "Source fallback for standalone records")
        try check(SmartListQuery.completedSections(in: all, query: "Grandchild").flatMap(\.rows).map(\.id) == [grandchild.id],
                  "Archive search exposed unrelated records")
        try check(SmartListQuery.badgeCount(for: .logbook, in: all) == completed.count, "Completed badge includes canceled or pending")
        print("PASS pending list membership, active counts, evening, archived tree, ancestor path, search and legacy statuses")
    }
}
