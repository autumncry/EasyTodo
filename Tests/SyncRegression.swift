import Foundation
import SwiftData

@main
struct SyncRegression {
    struct Failed: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func expect(_ value: Bool, _ message: String) throws {
        if !value { throw Failed(message) }
    }

    @MainActor
    static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @MainActor
    static func packet(_ items: [Item]) throws -> SyncSnapshot {
        guard let data = SnapshotCodec.encode(SnapshotCodec.make(from: items)),
              let snapshot = SnapshotCodec.decode(data) else { throw Failed("Snapshot round trip failed") }
        return snapshot
    }

    @MainActor
    static func merge(_ items: [Item], into context: ModelContext) throws -> Int {
        SnapshotMerger.apply(try packet(items), context: context)
    }

    @MainActor
    static func run() throws {
        let a = try store()
        let b = try store()
        let left = a.mainContext
        let right = b.mainContext
        let parent = try ItemActions.add(title: "Parent", parent: nil, context: left)
        let child = try ItemActions.add(title: "Child", parent: parent, context: left)
        let oldTrash = try ItemActions.add(title: "Earlier deletion", parent: parent, context: left)
        ItemActions.softDelete(oldTrash, context: left)
        ItemActions.schedule(parent, bucket: .evening, context: left)
        let revision = Date(timeIntervalSinceReferenceDate: 850_000_000.125)
        parent.modifiedAt = revision
        let group = [parent, child, oldTrash]
        try expect(try merge(group, into: right) == 3, "Initial merge failed")
        let received = try right.fetch(FetchDescriptor<Item>())
        guard let peer = received.first(where: { $0.id == parent.id }),
              let peerChild = received.first(where: { $0.id == child.id }),
              let peerOldTrash = received.first(where: { $0.id == oldTrash.id }) else { throw Failed("Missing items") }
        try expect(peer.isEvening, "Evening flag lost on the wire")
        try expect(peer.modifiedAt == revision, "Subsecond revision lost")
        try expect(peerChild.parent?.id == peer.id, "Hierarchy lost")
        try expect(try merge(group, into: right) == 0, "Duplicate snapshot changed records")
        let before = child.modifiedAt
        child.editText(\.title, to: "Checklist rename")
        try expect(try child.modifiedAt > before && merge([child], into: right) == 1, "Checklist edit did not propagate")
        try expect(peerChild.title == "Checklist rename", "Renamed entry missing")
        let after = child.modifiedAt
        child.editText(\.title, to: "Checklist rename")
        try expect(after == child.modifiedAt, "No-op edit advanced the revision")

        peer.title = "Edit on second device"
        peer.modifiedAt = revision.addingTimeInterval(0.25)
        try expect(try merge([peer], into: left) == 1 && parent.title == peer.title, "Later edit within the same second lost")
        parent.title = "Concurrent A"
        peer.title = "Concurrent B"
        let initialLeft = try packet([parent])
        let initialRight = try packet([peer])
        _ = SnapshotMerger.apply(initialRight, context: left)
        _ = SnapshotMerger.apply(initialLeft, context: right)
        try expect(parent.title == peer.title, "Concurrent equal-time edits diverged")

        ItemActions.softDelete(parent, context: left)
        try expect(try merge(group, into: right) == 2 && peer.isInTrash && peerChild.isInTrash, "Delete did not reach the peer")
        ItemActions.restore(peer, context: right)
        try expect(try merge(received, into: left) == 2, "Restore did not reach the original device")
        try expect(!parent.isInTrash && !child.isInTrash && oldTrash.isInTrash && peerOldTrash.isInTrash,
                   "Restore must recover only children deleted with the parent")
        try expect(try merge(group, into: right) == 0, "Restored devices did not converge")

        // Old apps omit evening and high-precision dates. A newer title edit from them
        // must preserve an existing evening flag and still be accepted by new peers.
        let outgoing = SnapshotCodec.encode(SnapshotCodec.make(from: [peer]))!
        let oldDecoder = JSONDecoder()
        oldDecoder.dateDecodingStrategy = .iso8601
        let oldView = try oldDecoder.decode(LegacySnapshot.self, from: outgoing)
        try expect(oldView.items[0].id == peer.id && oldView.items[0].title == peer.title, "Older decoder rejected updated packet")
        let raw = try LegacySnapshot.fixture(for: peer)
        guard let legacy = SnapshotCodec.decode(raw) else { throw Failed("Legacy snapshot rejected") }
        try expect(SnapshotMerger.apply(legacy, context: left) == 1, "Legacy update was skipped")
        try expect(parent.isEvening && parent.title == "Legacy edit", "Legacy edit cleared known evening state")

        try verifyHierarchyMoves()
        try verifyPurges()
        try verifyLegacyAliases()
        print("PASS: snapshot precision, concurrent edits, legacy compatibility, subtree restore/purge, sidebar pin ordering and alias replay")
    }

    @MainActor
    static func verifyHierarchyMoves() throws {
        let container = try store(), c = container.mainContext
        let area = try ItemActions.add(title: "Area", kind: .area, parent: nil, context: c)
        let project = try ItemActions.add(title: "Project", kind: .project, parent: area, context: c)
        let task = try ItemActions.add(title: "Task", parent: project, context: c)
        let extra = try ItemActions.add(title: "New project", kind: .project, parent: task, context: c)
        try expect(extra.parent?.id == area.id, "New project must attach to its containing area")
        let newArea = try ItemActions.add(title: "Second area", kind: .area, parent: area, context: c)
        try expect(newArea.parent == nil, "Areas must be created at the root")
        ItemActions.reparent(area, to: project, context: c)
        ItemActions.reparent(extra, to: project, context: c)
        try expect(area.parent == nil && extra.parent?.id == area.id, "Invalid parent was accepted")
        try expect(!ItemActions.canReparent(project, to: project) && !ItemActions.canReparent(task, to: task), "Cycle check failed")
        ItemActions.indent(extra, context: c)
        try expect(extra.parent?.id == area.id, "Indent put project in another project")
        let oldNested = Item(title: "Old nested project", kind: .project, parent: task)
        c.insert(oldNested)
        try c.save()
        try expect(oldNested.parent?.id == task.id, "Old stored project should stay in place")
        ItemActions.outdent(oldNested, context: c)
        try expect(oldNested.parent?.id == area.id, "Legacy outdent failed to find nearest valid ancestor")
        ItemActions.outdent(oldNested, context: c)
        try expect(oldNested.parent == nil, "Outdent from area should move project to root")
        ItemActions.reparent(task, to: extra, context: c)
        try expect(task.parent?.id == extra.id, "Ordinary tasks must still move into projects")
    }

    @MainActor
    static func verifyPurges() throws {
        let a = try store()
        let b = try store()
        let left = a.mainContext, right = b.mainContext
        let parent = try ItemActions.add(title: "Private project title", parent: nil, context: left)
        let child = try ItemActions.add(title: "Private child title", parent: parent, context: left)
        let keep = try ItemActions.add(title: "Keep", parent: nil, context: left)
        let parentID = parent.id, childID = child.id
        parent.notes = "Private notes for removal"
        parent.sortIndex = 375.25
        parent.isSidebarPinned = true
        parent.touch()
        let tag = Tag(name: "Private tag")
        left.insert(tag)
        parent.tags = [tag]
        try left.save()
        let stale = try packet([parent, child, keep])
        try expect(SnapshotMerger.apply(stale, context: right) == 3, "Setup sync failed")
        let peer = try right.fetch(FetchDescriptor<Item>()).first { $0.id == parentID }!
        try expect(peer.isSidebarPinned && !peer.isFlagged && peer.sortIndex == 375.25, "Sidebar pin changed the flag or ordering")
        var old = stale
        old.items[0].sidebarPinned = nil
        old.items[0].preciseModifiedAt = peer.modifiedAt.addingTimeInterval(10).timeIntervalSinceReferenceDate
        _ = SnapshotMerger.apply(old, context: right)
        try expect(peer.isSidebarPinned, "Old clients cleared the sidebar pin")

        try ItemActions.permanentlyDelete(keep, context: left)
        try expect(try left.fetchCount(FetchDescriptor<Item>()) == 3, "Purged a live item")
        ItemActions.softDelete(parent, context: left)
        try ItemActions.permanentlyDelete(parent, context: left)
        let savedTags = try left.fetch(FetchDescriptor<Tag>())
        try expect(savedTags.allSatisfy { $0.items.isEmpty }, "Purged content still belongs to a tag")
        let outgoing = try SnapshotCodec.make(context: left)
        let wire = SnapshotCodec.encode(outgoing)!
        try expect(!String(decoding: wire, as: UTF8.self).contains("Private"), "Purged content leaked into outgoing snapshot")
        let legacy = JSONDecoder()
        legacy.dateDecodingStrategy = .iso8601
        let oldView = try legacy.decode(LegacySnapshot.self, from: wire)
        try expect(oldView.items.filter { $0.isDeleted && $0.title.isEmpty }.count == 2, "Old-build delete records missing")
        let incoming = SnapshotCodec.decode(wire)!
        _ = SnapshotMerger.apply(incoming, context: right)
        try expect(try right.fetch(FetchDescriptor<Item>()).map(\.id) == [keep.id], "Remote purge failed")
        try expect(try right.fetch(FetchDescriptor<PurgedItem>()).count == 2, "Subtree receipts missing")
        _ = SnapshotMerger.apply(stale, context: left)
        try expect(try left.fetchCount(FetchDescriptor<Item>()) == 1, "Old packet revived purge")
        try expect(SnapshotMerger.apply(incoming, context: right) == 0, "Purge replay was not idempotent")

        var concurrent = stale
        concurrent.items = concurrent.items.filter { $0.id == parentID }
        concurrent.items[0].preciseModifiedAt = Date().addingTimeInterval(300).timeIntervalSinceReferenceDate
        let lateChild = Item(title: "Late new child", parent: nil)
        var lateRow = SnapshotCodec.record(lateChild)
        lateRow.parentID = childID
        concurrent.items.append(lateRow)
        _ = SnapshotMerger.apply(concurrent, context: right)
        let surviving = try right.fetch(FetchDescriptor<Item>())
        try expect(surviving.count == 2 && surviving.first(where: { $0.id == lateChild.id })?.parent == nil,
                   "An independently-created offline child should survive at the root")
        try expect(try right.fetchCount(FetchDescriptor<PurgedItem>()) == 2, "Wrongly purged an independent child")
        try expect(SnapshotMerger.apply(concurrent, context: right) == 0, "Repeated offline stale edit changed receipts")
        let markers = try SnapshotCodec.make(context: right).items.filter { $0.isPurged == true }
        try expect(markers.first(where: { $0.id == parentID })!.modifiedAt > concurrent.items[0].revision,
                   "Old client would keep its later offline edit")

        let oldSeed = Item(title: "Legacy seed alias")
        right.insert(LegacySeedAlias(oldSeed, canonicalID: parentID))
        try right.save()
        _ = SnapshotMerger.apply(try packet([oldSeed]), context: right)
        let aliasPacket = try SnapshotCodec.make(context: right)
        try expect(aliasPacket.items.contains(where: { $0.id == oldSeed.id && $0.isPurged == true }), "Legacy UUID was not retired")
        let grandparent = try ItemActions.add(title: "Active grandparent", parent: nil, context: left)
        ItemActions.reparent(keep, to: grandparent, context: left)
        let restored = try ItemActions.add(title: "Independently restored", parent: keep, context: left)
        let moved = try ItemActions.add(title: "Moved to safety", parent: keep, context: left)
        ItemActions.softDelete(keep, context: left)
        ItemActions.restore(restored, context: left)
        ItemActions.restore(moved, context: left)
        ItemActions.reparent(moved, to: nil, context: left)
        try ItemActions.emptyTrash(context: left)
        let afterEmptying = try left.fetch(FetchDescriptor<Item>())
        try expect(afterEmptying.count == 3 && restored.parent?.id == grandparent.id && moved.parent == nil,
                   "Empty trash cascaded into an independently restored or moved item")
    }

    @MainActor
    static func verifyLegacyAliases() throws {
        let container = try store()
        let context = container.mainContext
        let canonical = try ItemActions.add(title: "Migrated", parent: nil, context: context)
        let first = Item(title: "Old copy A")
        let second = Item(title: "Old copy B")
        let floor = Date(timeIntervalSinceReferenceDate: 850_000_001)
        canonical.modifiedAt = floor
        for old in [first, second] {
            old.modifiedAt = floor
            context.insert(LegacySeedAlias(old, canonicalID: canonical.id))
        }
        try context.save()
        try expect(try merge([first, second], into: context) == 0, "Stale aliases revived migrated data")
        first.modifiedAt = floor.addingTimeInterval(1)
        second.modifiedAt = floor.addingTimeInterval(2)
        let child = Item(title: "New child on older device", parent: second)
        let oldPacket = try packet([first, second, child])
        try expect(SnapshotMerger.apply(oldPacket, context: context) == 2, "Colliding alias updates should select one winner")
        try expect(canonical.title == second.title, "Latest legacy alias edit lost")
        let rows = try context.fetch(FetchDescriptor<Item>())
        try expect(rows.count == 2 && rows.first(where: { $0.id == child.id })?.parent?.id == canonical.id,
                   "Legacy parent remapping failed")
        try expect(SnapshotMerger.apply(oldPacket, context: context) == 0, "Replayed alias packet changed the store")
    }

    @MainActor
    static func main() {
        do { try run() }
        catch { print("FAIL: \(error)"); exit(1) }
    }
}

// Shape and decoder used by builds predating the high-precision and evening fields.
private struct LegacySnapshot: Decodable {
    let deviceName: String
    let sentAt: Date
    let tags: [String]
    let items: [Entry]

    struct Entry: Decodable {
        let id: UUID
        let title: String
        let notes: String
        let kind, status: Int
        let createdAt, modifiedAt: Date
        let completedAt, startDate, deadline, reminder: Date?
        let isSomeday, isPinned, isDeleted: Bool
        let sortIndex: Double
        let deletedAt: Date?
        let parentID: UUID?
        let tagNames: [String]
    }

    static func fixture(for item: Item) throws -> Data {
        let formatter = ISO8601DateFormatter()
        let next = formatter.string(from: item.modifiedAt.addingTimeInterval(5))
        let entry: [String: Any] = [
            "id": item.id.uuidString, "title": "Legacy edit", "notes": "",
            "kind": item.kindRaw, "status": item.statusRaw,
            "createdAt": formatter.string(from: item.createdAt), "modifiedAt": next,
            "isSomeday": false, "isPinned": false, "sortIndex": 0, "isDeleted": false,
            "tagNames": []
        ]
        return try JSONSerialization.data(withJSONObject: [
            "deviceName": "Older EasyTodo", "sentAt": next, "tags": [], "items": [entry]
        ])
    }
}
