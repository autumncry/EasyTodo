import Foundation
import SwiftData

@main
struct SidebarOrganizationChecks {
    enum Failure: Error { case assertion(String) }

    @MainActor static func main() throws {
        let schema = Schema([Item.self, Tag.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let store = try ModelContainer(for: schema, configurations: config)
        let context = store.mainContext
        func make(_ title: String, _ kind: ItemKind, _ index: Double, under parent: Item? = nil) -> Item {
            let item = Item(title: title, kind: kind, parent: parent)
            item.sortIndex = index
            context.insert(item)
            return item
        }
        func check(_ value: Bool, _ label: String) throws {
            if !value { throw Failure.assertion(label) }
        }

        let work = make("Work", .area, 1000)
        let home = make("Home", .area, 3000)
        let a = make("A", .project, 2000)
        let b = make("B", .project, 4000)
        let oldTask = make("Legacy task", .todo, 1000, under: work)
        let nested = make("Legacy project", .project, 2000, under: oldTask)
        let depth = make("Nested task", .todo, 1000, under: nested)
        try context.save()
        let org = SidebarOrganization(items: try context.fetch(FetchDescriptor<Item>()))
        func names(_ area: Item? = nil) -> [String] { org.children(of: area).map(\.title) }

        try check(names() == ["Work","A","Home","B"], "Mixed root order")
        try check(names(work) == ["Legacy project"], "Display legacy project under nearest area")
        try org.togglePin(nested, context: context)
        try check(nested.isSidebarPinned && nested.parent?.id == oldTask.id && depth.parent?.id == nested.id,
                  "Pin narrowed to the existing hierarchy")
        try org.togglePin(nested, context: context)
        try check(!nested.isSidebarPinned && nested.parent?.id == oldTask.id && depth.parent?.id == nested.id,
                  "Unpin preserved legacy parent and children")
        let unchanged = Dictionary(uniqueKeysWithValues: [work,home,b].map { ($0.id,$0.modifiedAt) })
        try org.move(a, to: .endOf(work.id), context: context)
        try check(a.parent?.id == work.id && names(work) == ["Legacy project","A"], "Move into area")
        try org.move(a, to: .before(nested.id), context: context)
        try check(names(work) == ["A","Legacy project"], "Reorder inside area")
        try org.move(a, to: .endOf(nil), context: context)
        try check(a.parent == nil && names() == ["Work","Home","B","A"], "Move out to root")
        try check([work,home,b].allSatisfy { unchanged[$0.id] == $0.modifiedAt }, "Sparse move touched unrelated nodes")
        try org.move(work, to: .after(b.id), context: context)
        try check(names() == ["Home","B","Work","A"], "Move area after top-level project")
        try check(!org.canMove(home, to: .endOf(work.id)), "Area nesting disallowed")
        try check(!org.canMove(home, to: .before(nested.id)), "Area cannot reorder inside an area")
        try check(!org.canMove(a, to: .before(a.id)), "Self target rejected")

        try org.togglePin(work, context: context)
        try org.togglePin(a, context: context)
        try check(names() == ["A","Work","Home","B"], "Newly pinned node starts its level")
        try org.move(a, to: .after(work.id), context: context)
        try check(names() == ["Work","A","Home","B"], "Pinned siblings can reorder")
        try check(!org.canMove(b, to: .before(work.id)), "Unpinned cannot drop inside pinned group")
        try org.move(a, to: .endOf(home.id), context: context)
        try check(a.isSidebarPinned && names(home) == ["A"] && names() == ["Work","Home","B"], "Pin is local to its level")
        try org.togglePin(work, context: context)
        work.sortIndex = 512
        home.sortIndex = 512
        b.sortIndex = 1024
        try context.save()
        let original = org.children(of: nil)
        let second = original[1]
        try org.move(b, to: .before(second.id), context: context)
        let ordered = org.children(of: nil)
        try check(ordered[1].id == b.id && Set(ordered.map(\.sortIndex)).count == ordered.count,
                  "Reindex tied ranks without ambiguous ordering")

        let restored = ModelContext(store)
        let reloaded = SidebarOrganization(items: try restored.fetch(FetchDescriptor<Item>()))
        let loadedHome = reloaded.items.first { $0.id == home.id }!
        try check(reloaded.children(of: loadedHome).map(\.id) == [a.id], "Saved parent and order")
        try check(reloaded.children(of: loadedHome)[0].isSidebarPinned, "Saved pin")
        let loadedWork = reloaded.items.first { $0.id == work.id }!
        let loadedNested = reloaded.items.first { $0.id == nested.id }!
        try check(!loadedWork.isSidebarPinned && !loadedNested.isSidebarPinned &&
                  loadedNested.parent?.id == oldTask.id, "Saved unpin without altering hierarchy")
        let newTop = try ItemActions.add(title: "New top project", kind: .project, parent: nil, context: context)
        let nextTop = try ItemActions.add(title: "Next top project", kind: .project, parent: nil, context: context)
        try check(newTop.sortIndex > ordered.last!.sortIndex && nextTop.sortIndex > newTop.sortIndex,
                  "New top-level projects append in creation order")

        let savedParent = a.parent?.id
        let savedRank = a.sortIndex
        let savedRevision = a.modifiedAt
        try SidebarOrganization.rename(a, to: "  新项目名称 ", context: context)
        try SidebarOrganization.rename(home, to: "新区域名称", context: context)
        try check(a.title == "新项目名称" && a.modifiedAt > savedRevision, "Rename publishes a trimmed title and revision")
        try check(a.parent?.id == savedParent && a.sortIndex == savedRank && a.isSidebarPinned, "Rename preserves hierarchy, rank, and pin")
        let unchangedRevision = a.modifiedAt
        try SidebarOrganization.rename(a, to: a.title, context: context)
        try check(a.modifiedAt == unchangedRevision, "Unchanged title stays idempotent")
        do {
            try SidebarOrganization.rename(home, to: "  ", context: context)
            throw Failure.assertion("Accepted empty name")
        } catch SidebarOrganization.RenameError.emptyName { }
        let renamedRows = try ModelContext(store).fetch(FetchDescriptor<Item>())
        try check(renamedRows.first { $0.id == a.id }?.title == "新项目名称" &&
                  renamedRows.first { $0.id == home.id }?.title == "新区域名称", "Project and area names survive reopening")

        print("PASS sidebar mixed roots, area moves, drop boundaries, legacy pin, tied ranks, persisted order")
    }
}
