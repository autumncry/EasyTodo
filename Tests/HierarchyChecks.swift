import Foundation
import SwiftData

@main @MainActor
struct HierarchyChecks {
    struct Failure: Error { let message: String }
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }
    static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    static func exerciseLocal() throws {
        let db = try store(), c = db.mainContext
        let area = try ItemActions.add(title: "A", kind: .area, parent: nil, context: c)
        let project = try ItemActions.add(title: "P", kind: .project, parent: area, context: c)
        let heading = try ItemActions.add(title: "H", kind: .heading, parent: project, context: c)
        var levels = [heading]
        for i in 2...5 { levels.append(try ItemActions.add(title: "L\(i)", parent: levels.last, context: c)) }
        let fourth = levels[3], fifth = levels[4]
        try require(area.listDepth == 0 && project.listDepth == 0 && levels.map(\.listDepth) == [1,2,3,4,5], "Visible levels")
        try require(!ItemActions.canAdd(.todo, under: fifth) && !ItemActions.addChecklistItem(to: fifth, title: "blocked", context: c), "Maximum level bypass")
        let originalCount = try c.fetchCount(FetchDescriptor<Item>())
        do { _ = try ItemActions.add(title: "blocked", parent: fifth, context: c); throw Failure(message: "Sixth task accepted") }
        catch is ItemActions.HierarchyError {}
        let secondRoot = try ItemActions.add(title: "Another root", parent: project, context: c)
        let leaf = try ItemActions.add(title: "Its leaf", parent: secondRoot, context: c)
        try require(!ItemActions.canReparent(secondRoot, to: fourth), "Moving a subtree must consider its leaf")
        ItemActions.reparent(secondRoot, to: fourth, context: c)
        try require(secondRoot.parent?.id == project.id && leaf.listDepth == 2, "Invalid move changed the tree")
        try require(ItemActions.canReparent(secondRoot, to: levels[2]), "A five-level result was disallowed")
        try require(!ItemActions.canReparent(project, to: area.children.first { $0.id == project.id }), "Cycle allowed")
        try require(try c.fetchCount(FetchDescriptor<Item>()) == originalCount + 2, "Rejected operation wrote rows")

        var draft = Draft(target: .node(fourth.id))
        draft.title = "Draft"
        draft.checklist = [.init(title: "A required sixth-level checklist line")]
        let items = try c.fetch(FetchDescriptor<Item>())
        do { _ = try draft.save(in: .node(fourth.id), items: items, allTags: [], context: c); throw Failure(message: "Draft made a sixth level") }
        catch is ItemActions.HierarchyError {}
        try require(try c.fetchCount(FetchDescriptor<Item>()) == originalCount + 2 && draft.checklist.count == 1, "Draft validation was not atomic")
        draft.checklist = [.init(title: " ")]
        let saved = try draft.save(in: .node(fourth.id), items: items, allTags: [], context: c)
        try require(saved.listDepth == 5 && saved.children.isEmpty, "Fifth-level draft without checklist")
        try require(ItemActions.addChecklistItem(to: levels[2], title: "allowed", context: c), "Valid checklist rejected")

        let move = try ItemActions.add(title: "Fourth-level sibling", parent: levels[2], context: c)
        let underneath = try ItemActions.add(title: "Fifth-level leaf", parent: move, context: c)
        try require(!ItemActions.canIndent(move, context: c), "Indent did not check the whole subtree")
        ItemActions.indent(move, context: c)
        try require(move.parent?.id == levels[2].id && underneath.listDepth == 5, "Indent bypassed depth validation")
        let single = try ItemActions.add(title: "Fourth-level leaf", parent: levels[2], context: c)
        try require(ItemActions.canIndent(single, context: c), "Legal indent unavailable")
        ItemActions.indent(single, context: c)
        try require(single.listDepth == 5, "Legal indent failed")
        let oldSixth = Item(title: "Legacy sixth", parent: fifth)
        let oldSeventh = Item(title: "Legacy seventh", parent: oldSixth)
        c.insert(oldSixth); c.insert(oldSeventh); try c.save()
        let peer = try store(), other = peer.mainContext
        var legacy = try SnapshotCodec.make(context: c)
        legacy.hierarchyLimit = nil
        _ = SnapshotMerger.apply(legacy, context: other)
        let all = try other.fetch(FetchDescriptor<Item>())
        try require(all.first { $0.id == oldSeventh.id }?.listDepth == 7, "Valid legacy tree clipped by sync")
        oldSeventh.editText(\.notes, to: "Still editable")
        ItemActions.outdent(oldSixth, context: c)
        try require(oldSixth.listDepth == 5 && oldSeventh.listDepth == 6, "Incremental reduction of a legacy subtree was denied")
        ItemActions.outdent(oldSixth, context: c)
        try require(oldSeventh.listDepth == 5 && oldSeventh.notes == "Still editable", "Legacy contents were lost")
    }
    static func exerciseSync(leafRevision: TimeInterval, rootRevision: TimeInterval) throws {
        let a = try store(), b = try store()
        let left = a.mainContext, right = b.mainContext
        let root = try ItemActions.add(title: "Root", parent: nil, context: left)
        var last = root
        for i in 2...4 { last = try ItemActions.add(title: "Base \(i)", parent: last, context: left) }
        let extra = try ItemActions.add(title: "Another subtree", parent: nil, context: left)
        let wrapper = try ItemActions.add(title: "New parent", parent: nil, context: left)
        _ = SnapshotMerger.apply(try SnapshotCodec.make(context: left), context: right)
        let rhs = try right.fetch(FetchDescriptor<Item>())
        let rightRoot = rhs.first { $0.id == root.id }!
        let rightWrapper = rhs.first { $0.id == wrapper.id }!
        ItemActions.reparent(extra, to: last, context: left)
        ItemActions.reparent(rightRoot, to: rightWrapper, context: right)
        let clock = Date().addingTimeInterval(60)
        extra.modifiedAt = clock.addingTimeInterval(leafRevision)
        rightRoot.modifiedAt = clock.addingTimeInterval(rootRevision)
        try left.save(); try right.save()
        let l = try SnapshotCodec.make(context: left), r = try SnapshotCodec.make(context: right)
        try require(extra.listDepth == 5 && rhs.allSatisfy { $0.listDepth <= 5 }, "Conflicting sources should each be valid")
        _ = SnapshotMerger.apply(l, context: right)
        _ = SnapshotMerger.apply(r, context: left)
        func links(_ context: ModelContext) throws -> [UUID: String] {
            Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Item>()).map { ($0.id, $0.parent?.id.uuidString ?? "") })
        }
        let result = try left.fetch(FetchDescriptor<Item>())
        let leftLinks = try links(left), rightLinks = try links(right)
        try require(result.count == 6 && result.allSatisfy { $0.listDepth <= 5 } && leftLinks == rightLinks, "Mixed concurrent paths must converge without losing rows")
        try require(SnapshotMerger.apply(try SnapshotCodec.make(context: left), context: right) == 0, "Corrected hierarchy replay")
        let cyclic = try store()
        var bad = r
        bad.hierarchyLimit = nil
        let x = bad.items.firstIndex { $0.id == wrapper.id }!
        let y = bad.items.firstIndex { $0.id == root.id }!
        bad.items[x].parentID = root.id; bad.items[y].parentID = wrapper.id
        _ = SnapshotMerger.apply(bad, context: cyclic.mainContext)
        let survivors = try cyclic.mainContext.fetch(FetchDescriptor<Item>())
        try require(survivors.count == 6 && survivors.allSatisfy { Item.depth(through: $0) != nil }, "Legacy circular snapshot created a model cycle")
        try require(SnapshotMerger.apply(bad, context: cyclic.mainContext) == 0, "Cycle replay rewrote repaired relationship")
    }

    static func main() throws {
        try exerciseLocal()
        try exerciseSync(leafRevision: 1, rootRevision: 2)
        try exerciseSync(leafRevision: 2, rootRevision: 1)
        try exerciseSync(leafRevision: 1, rootRevision: 1)
        print("PASS five-level hierarchy, indent, draft/checklist, legacy depth, cycle repair and concurrent move convergence")
    }
}
