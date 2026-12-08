import Foundation
import SwiftData

@main
struct OrderingChecks {
    struct Failure: Error { let reason: String }

    static func expect(_ actual: Bool, _ reason: String) throws {
        if !actual { throw Failure(reason: reason) }
    }

    @MainActor static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: config)
    }

    @MainActor static func packet(_ context: ModelContext) throws -> SyncSnapshot {
        let snap = try SnapshotCodec.make(context: context)
        guard let data = SnapshotCodec.encode(snap), let decoded = SnapshotCodec.decode(data)
        else { throw Failure(reason: "Snapshot could not be encoded or decoded") }
        return decoded
    }

    @MainActor static func main() throws {
        let left = try store(), right = try store()
        let db = left.mainContext, peer = right.mainContext
        var nextID = 0
        func make(_ name: String, _ index: Double, parent: Item? = nil, kind: ItemKind = .todo) -> Item {
            let item = Item(title: name, kind: kind, parent: parent)
            nextID += 1
            item.id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012ld", nextID))!
            item.sortIndex = index
            db.insert(item)
            return item
        }
        func roots(_ context: ModelContext) throws -> [UUID] {
            try context.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.parent == nil }))
                .filter(\.isVisibleInActiveLists).sorted(by: ItemOrdering.precedes).map(\.id)
        }

        let first = make("Root one", 100)
        let project = make("Project", 200, kind: .project)
        let last = make("Root last", 300)
        let task = make("Child A", 10, parent: project)
        let heading = make("Heading", 20, parent: project, kind: .heading)
        let hiddenInFilter = make("Child not flagged", 30, parent: project)
        let other = make("Child B", 40, parent: project)
        task.isFlagged = true
        other.isFlagged = true
        let grandA = make("Check A", 10, parent: task, kind: .checklist)
        let grandB = make("Check B", 20, parent: task, kind: .checklist)
        let unrelated = make("Same displayed depth, different parent", 10, parent: other)
        try db.save()
        let originalRevisions = [project, task, heading, hiddenInFilter, grandA, unrelated].map(\.modifiedAt)
        try expect(try ItemActions.reorder(last, relativeTo: first, after: false, context: db), "Root drop rejected")
        try expect(try roots(db) == [last.id, first.id, project.id] && last.parent == nil, "Root order or parent changed")
        try expect(try ItemOrdering.move(project, up: true, context: db), "Root upward action rejected")
        try expect(try roots(db) == [last.id, project.id, first.id], "Root upward action broken")
        try expect(!(try ItemOrdering.move(last, up: true, context: db)), "First root moved past start")
        try expect(project.activeChildren.map(\.id) == [task.id, heading.id, hiddenInFilter.id, other.id],
                   "Heading forced to end despite its stored rank")
        try expect(try ItemActions.reorder(other, relativeTo: task, after: true, context: db), "Filtered drop rejected")
        try expect(project.activeChildren.map(\.id) == [task.id, other.id, heading.id, hiddenInFilter.id],
                   "Sibling missing from filtered view was reordered incorrectly")
        let previous = other.modifiedAt
        try expect(try ItemActions.reorder(other, relativeTo: task, after: true, context: db), "Retry rejected")
        try expect(other.modifiedAt == previous, "No-op replay advanced a revision")
        try expect(try ItemActions.reorder(other, relativeTo: heading, after: true, context: db), "Cross-kind drop rejected")
        try expect(try ItemActions.reorder(grandB, relativeTo: grandA, after: false, context: db), "Nested checklist drop rejected")
        try expect(task.activeChildren.map(\.id) == [grandB.id, grandA.id], "Nested checklist order broken")
        try expect(!ItemActions.canReorder(grandB, relativeTo: unrelated) &&
                   !(try ItemActions.reorder(grandB, relativeTo: unrelated, after: true, context: db)),
                   "Matching displayed depth accepted different parents")
        try expect(!ItemActions.canReorder(task, relativeTo: grandB) && !ItemActions.canReorder(task, relativeTo: task),
                   "Same item or descendant accepted")
        try expect(other.parent?.id == project.id && grandB.parent?.id == task.id && unrelated.parent?.id == other.id,
                   "A drop reparented an item")
        try expect([task, heading, hiddenInFilter, grandA, unrelated].map(\.modifiedAt) == Array(originalRevisions.dropFirst()),
                   "Sparse moves touched unrelated records")

        let tied = make("Legacy ties", 400, kind: .project)
        let x = make("X", 2048, parent: tied)
        let y = make("Y", 2048, parent: tied, kind: .heading)
        let z = make("Z", 2048, parent: tied)
        let archived = make("Archived", 0, parent: tied)
        archived.status = .completed
        let trash = make("Trashed", 0, parent: tied)
        trash.deletedAt = Date()
        let hiddenRevisions = [archived, trash].map(\.modifiedAt)
        let previousX = x.modifiedAt
        let previousZ = z.modifiedAt
        try db.save()
        try expect(tied.activeChildren.map(\.id) == [x.id, y.id, z.id], "Ties not ordered by stable identity")
        try expect(try ItemActions.reorder(z, relativeTo: y, after: false, context: db), "Legacy tied-rank drop rejected")
        try expect(tied.activeChildren.map(\.id) == [x.id, z.id, y.id] &&
                   Set(tied.activeChildren.map(\.sortIndex)).count == 3, "Tied ranks not normalized in one save")
        try expect(x.modifiedAt > previousX && z.modifiedAt > previousZ && z.sortIndex == 2048,
                   "Moved item and normalized neighbor must advance their sync revisions")
        try expect(!ItemActions.canReorder(archived, relativeTo: z) && !ItemActions.canReorder(z, relativeTo: trash) &&
                   [archived, trash].map(\.modifiedAt) == hiddenRevisions, "Archived or deleted ranks were modified")
        x.sortIndex = 1
        z.sortIndex = 2
        y.sortIndex = Double(1).nextUp
        try db.save()
        try expect(try ItemActions.reorder(z, relativeTo: y, after: false, context: db), "No floating-point space")
        try expect(tied.activeChildren.map(\.id) == [x.id, z.id, y.id], "Adjacent doubles lost requested order")

        let converging = make("Four siblings", 500, kind: .project)
        let a = make("A", 100, parent: converging)
        let b = make("B", 200, parent: converging)
        let c = make("C", 300, parent: converging)
        let d = make("D", 400, parent: converging)
        try db.save()
        let base = try packet(db)
        _ = SnapshotMerger.apply(base, context: peer)
        let remoteItems = try peer.fetch(FetchDescriptor<Item>())
        let remotes = Dictionary(uniqueKeysWithValues: remoteItems.map { ($0.id, $0) })
        guard let remoteB = remotes[b.id], let remoteD = remotes[d.id], let remoteParent = remotes[converging.id]
        else { throw Failure(reason: "Peer setup failed") }
        try expect(try ItemActions.reorder(c, relativeTo: b, after: false, context: db), "Local concurrent drop rejected")
        try expect(try ItemActions.reorder(remoteD, relativeTo: remoteB, after: false, context: peer), "Peer concurrent drop rejected")
        let localSnapshot = try packet(db), remoteSnapshot = try packet(peer)
        _ = SnapshotMerger.apply(localSnapshot, context: peer)
        _ = SnapshotMerger.apply(remoteSnapshot, context: db)
        try expect(converging.activeChildren.map(\.id) == [a.id, c.id, d.id, b.id] &&
                   remoteParent.activeChildren.map(\.id) == converging.activeChildren.map(\.id),
                   "Concurrent drops into same gap did not converge")
        try expect(SnapshotMerger.apply(base, context: db) == 0, "Older snapshot reverted a newer order")
        let reopened = ModelContext(left)
        let saved = try reopened.fetch(FetchDescriptor<Item>())
        try expect(saved.first { $0.id == task.id }?.activeChildren.map(\.id) == [grandB.id, grandA.id] &&
                   saved.first { $0.id == tied.id }?.activeChildren.map(\.id) == [x.id, z.id, y.id],
                   "A fresh context lost the nested or repaired order")
        print("PASS same-parent ordering: roots, mixed kinds, filters, grandchildren, stale ties, retries and peer convergence")
    }
}
