import Foundation
import SwiftData

@main
@MainActor
struct CompletionRegression {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    static func snapshot(_ context: ModelContext) throws -> SyncSnapshot {
        guard let bytes = SnapshotCodec.encode(try SnapshotCodec.make(context: context)),
              let packet = SnapshotCodec.decode(bytes) else { throw Failure("Snapshot round trip failed") }
        return packet
    }

    static func run() throws {
        let a = try store(), b = try store()
        let left = a.mainContext, right = b.mainContext
        let project = try ItemActions.add(title: "Project", kind: .project, parent: nil, context: left)
        let parent = try ItemActions.add(title: "Parent", parent: project, context: left)
        let intermediate = try ItemActions.add(title: "Previously completed", parent: parent, context: left)
        let child = try ItemActions.add(title: "Open grandchild", parent: intermediate, context: left)
        let sibling = try ItemActions.add(title: "Second open child", parent: parent, context: left)
        let hidden = try ItemActions.add(title: "In trash", parent: parent, context: left)
        ItemActions.softDelete(hidden, context: left)
        let canceled = try ItemActions.add(title: "Historical cancellation", parent: nil, context: left)
        canceled.status = .canceled
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        parent.startDate = start
        let rank = parent.sortIndex
        // This shape exists in pre-cascade stores: a closed intermediate with open descendants.
        intermediate.status = .completed
        intermediate.completedAt = Date(timeIntervalSince1970: 1_780_000_000.875)
        let completedBefore = intermediate.completedAt
        try left.save()
        try require(intermediate.isArchived && !intermediate.isPendingArchive && canceled.isArchived, "Legacy classification")

        let changedChildren = try ItemActions.toggle(parent, context: left, source: "今天")
        try require(changedChildren == 2, "Count should include the open grandchild under a completed intermediate")
        try require(parent.isPendingArchive && child.isPendingArchive && sibling.isPendingArchive, "Newly completed must wait for archive")
        try require(parent.completionSource == "今天" && child.completionSource == "今天" && sibling.completionSource == "今天", "Source missing from cascade")
        try require(intermediate.isArchived && intermediate.completedAt == completedBefore && intermediate.completionSource == nil, "Overwrote older completion")
        try require(!hidden.isCompleted && !hidden.isPendingArchive, "Completed trashed child")
        try require(parent.parent?.id == project.id && parent.sortIndex == rank && parent.startDate == start, "Completion moved task")
        let completedAt = parent.completedAt
        let packet = try snapshot(left)
        _ = SnapshotMerger.apply(packet, context: right)
        let remoteRows = try right.fetch(FetchDescriptor<Item>())
        let remote = remoteRows.first { $0.id == parent.id }!
        let remoteGrandchild = remoteRows.first { $0.id == child.id }!
        try require(remote.isPendingArchive && remote.completionSource == "今天" && remote.completedAt == completedAt,
                    "Pending status, completion date or source lost in sync")
        try require(SnapshotMerger.apply(packet, context: right) == 0, "Pending snapshot replay changed records")

        var oldEdit = packet
        oldEdit.items = [oldEdit.items.first(where: { $0.id == parent.id })!]
        oldEdit.items[0].title = "Same completion edited on old app"
        oldEdit.items[0].modifiedAt = Date().addingTimeInterval(20)
        oldEdit.items[0].completionArchived = nil
        oldEdit.items[0].completionSource = nil
        oldEdit.items[0].completionBatchID = nil
        oldEdit.items[0].preciseCompletedAt = nil
        oldEdit.items[0].preciseModifiedAt = nil
        _ = SnapshotMerger.apply(oldEdit, context: right)
        try require(remote.isPendingArchive && remote.completionSource == "今天" && remote.completedAt == completedAt, "Old client stripped new state on edit")

        ItemActions.softDelete(sibling, context: left)
        _ = SnapshotMerger.apply(try snapshot(left), context: right)
        try require(try ItemActions.archiveCompleted(context: right) == 2, "Global archive should ignore trash and historical completions")
        try require(remote.isArchived && remote.completionSource == "今天" && remote.completedAt == completedAt, "Archive lost origin or timestamp")
        try require(try ItemActions.archiveCompleted(context: right) == 0, "Global archive should be idempotent")
        _ = SnapshotMerger.apply(try snapshot(right), context: left)
        try require(parent.isArchived && parent.parent?.id == project.id, "Archive did not reach original client")

        let reopened = try ItemActions.toggle(remoteGrandchild, context: right)
        try require(reopened == 0, "Reopen must not report cascade completions")
        let reopenedAncestor = remoteRows.first { $0.id == intermediate.id }!
        try require(remoteGrandchild.status == .open && remoteGrandchild.completionSource == nil &&
                    remoteGrandchild.completedAt == nil && reopenedAncestor.status == .open && remote.status == .open,
                    "Opening a nested task must reopen its closed ancestors")
        try require(remote.parent?.id == project.id && remote.startDate == start && remote.sortIndex == rank, "Reopen broke original location")
        _ = SnapshotMerger.apply(try snapshot(right), context: left)
        try require(!parent.isArchived && !child.isCompleted && child.parent?.id == intermediate.id && parent.completionSource == nil, "Reopen failed across devices")
        try require(try ItemActions.toggle(child, context: left, source: "#Home") == 0 && child.completionSource == "#Home", "Recompletion retained old source")
        try require(try ItemActions.toggle(child, context: left) == 0, "Undo completion")
        _ = try ItemActions.toggle(child, context: left)
        try require(child.isPendingArchive && child.completionSource == nil && child.parent?.id == intermediate.id, "Node completion should use hierarchy")
        try verifyBatchUndo()
        print("PASS completion cascade, archived ancestors, legacy completion, pending/archive sync, captured origin, reopen and trash")
    }

    static func verifyBatchUndo() throws {
        let a = try store(), b = try store()
        let left = a.mainContext, right = b.mainContext
        let parent = try ItemActions.add(title: "Parent", parent: nil, context: left)
        let first = try ItemActions.add(title: "First", parent: parent, context: left)
        let nested = try ItemActions.add(title: "Nested", parent: first, context: left)
        let independent = try ItemActions.add(title: "Previously checked", parent: parent, context: left)
        let canceled = try ItemActions.add(title: "Canceled earlier", parent: parent, context: left)
        canceled.status = .canceled
        _ = try ItemActions.toggle(independent, context: left, source: "已加旗帜")
        try require(try ItemActions.toggle(parent, context: left, source: "收件箱") == 2, "Count must omit canceled or independently completed rows")
        let batch = parent.completionBatchID
        try require(batch != nil && first.completionBatchID == batch && nested.completionBatchID == batch &&
                    independent.completionBatchID != batch && canceled.status == .canceled, "Independent states joined completion batch")
        _ = try ItemActions.archiveCompleted(context: left)
        _ = SnapshotMerger.apply(try snapshot(left), context: right)
        let received = try right.fetch(FetchDescriptor<Item>())
        let remoteParent = received.first { $0.id == parent.id }!
        try require(remoteParent.completionBatchID == batch, "Batch not transmitted")
        _ = try ItemActions.toggle(remoteParent, context: right)
        _ = SnapshotMerger.apply(try snapshot(right), context: left)
        try require(parent.isOpen && first.isOpen && nested.isOpen && nested.completionBatchID == nil,
                    "Undo after archive failed to restore the entire original batch")
        try require(independent.isArchived && independent.completionSource == "已加旗帜" && canceled.status == .canceled,
                    "Undo cleared an independently completed or canceled child")
        _ = try ItemActions.toggle(canceled, context: left)
        try require(canceled.isOpen, "Explicit reopen of a canceled historical record failed")

        _ = try ItemActions.toggle(parent, context: left, source: "随时")
        _ = try ItemActions.toggle(nested, context: left)
        try require(nested.isOpen && first.isOpen && parent.isOpen && canceled.isPendingArchive && independent.isArchived,
                    "Undo of one descendent must not reopen siblings")
        _ = try ItemActions.toggle(parent, context: left)
        let newTask = try ItemActions.add(title: "New active task", parent: first, context: left)
        try require(newTask.isOpen && first.isOpen && parent.isOpen, "Added open child stranded under a completed ancestor")
    }

    static func main() {
        do { try run() }
        catch { print("FAIL: \(error)"); exit(1) }
    }
}
