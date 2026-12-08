import Foundation
import SwiftData

@main
@MainActor
struct SeedRegression {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static let projectName = "周末出行"
    static let sampleCount = 12
    static func require(_ valid: Bool, _ message: String) throws {
        if !valid { throw Failure(description: message) }
    }

    static func store() throws -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    static func imported() throws -> ModelContainer {
        let container = try store()
        UserDefaults.standard.removeObject(forKey: SeedLoader.flagKey)
        SeedLoader.importIfNeeded(context: container.mainContext)
        return container
    }

    // Reproduce the old import: separate per-install UUIDs, one-time sample dates,
    // creation and modification within the same burst.
    static func legacyPacket(from seed: [Item], at base: Date) -> SyncSnapshot {
        var packet = SnapshotCodec.make(from: seed)
        let ids = Dictionary(uniqueKeysWithValues: packet.items.map { ($0.id, UUID()) })
        for index in packet.items.indices {
            let original = packet.items[index]
            packet.items[index].id = ids[original.id]!
            packet.items[index].parentID = original.parentID.flatMap { ids[$0] }
            packet.items[index].createdAt = base
            packet.items[index].modifiedAt = base
            packet.items[index].startDate = nil
            packet.items[index].isEvening = nil
            packet.items[index].preciseModifiedAt = nil
            packet.items[index].preciseDeletedAt = nil
        }
        return packet
    }

    static func run() throws {
        let a = try imported(), b = try imported()
        let first = try a.mainContext.fetch(FetchDescriptor<Item>())
        let second = try b.mainContext.fetch(FetchDescriptor<Item>())
        try require(first.count == sampleCount && second.count == sampleCount, "Seed resource not loaded")
        try require(Set(first.map(\.id)) == Set(second.map(\.id)), "Same bundled seed produced different item IDs")
        let seedTags = try a.mainContext.fetch(FetchDescriptor<Tag>())
        let peerTags = try b.mainContext.fetch(FetchDescriptor<Tag>())
        try require(seedTags.count == 3 && Set(seedTags.map(\.id)) == Set(peerTags.map(\.id)), "Unstable tag IDs")
        let complete = try store(), context = complete.mainContext
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let pristine = legacyPacket(from: first, at: base)
        var edited = legacyPacket(from: first, at: base.addingTimeInterval(200))
        let root = try index(projectName, in: edited)
        let field = try index("带上雨具", in: edited)
        let removed = try index("预订住处", in: edited)
        let stableField = first.first { $0.title == "带上雨具" }!.id
        let stableRemoved = first.first { $0.title == "预订住处" }!.id
        let oldField = edited.items[field].id
        let oldRoot = edited.items[root].id
        edited.items[field].notes = "Preserve these personal notes"
        edited.items[field].modifiedAt = base.addingTimeInterval(500)
        edited.items[removed].isDeleted = true
        edited.items[removed].deletedAt = base.addingTimeInterval(600)
        var custom = edited.items[field]
        custom.id = UUID()
        custom.title = "Extra child"
        custom.parentID = oldRoot
        var sameName = edited.items[root]
        sameName.id = UUID()
        sameName.notes = "My own project"
        edited.items += [custom, sameName]
        let snapshot = SyncSnapshot(deviceName: "older", sentAt: base, tags: [],
                                    items: pristine.items + edited.items)
        _ = SnapshotMerger.apply(snapshot, context: context)
        try SeedLoader.reconcileIfNeeded(context: context)
        try context.save()
        let canonicalRoot = first.first { $0.title == projectName }!.id
        let rows = try context.fetch(FetchDescriptor<Item>())
        try require(rows.count == sampleCount + 2, "Unexpected data loss or duplicates after migration: \(rows.count)")
        try require(rows.first { $0.id == stableField }?.notes == edited.items[field].notes, "Edited note lost")
        try require(rows.first { $0.id == stableRemoved }?.isInTrash == true, "Deleted seed resurrected")
        try require(rows.first { $0.id == custom.id }?.parent?.id == canonicalRoot, "Extra child lost or detached")
        try require(rows.contains { $0.id == sameName.id && $0.notes == sameName.notes }, "Custom same-name root lost")
        let replay = try SeedLoader.remapLegacy(snapshot, context: context)
        try require(replay.items.count == 2 && replay.items.first { $0.id == custom.id }?.parentID == canonicalRoot,
                    "Old seed IDs resurrected or custom parent link lost on replay")
        _ = SnapshotMerger.apply(replay, context: context)
        try require(try context.fetchCount(FetchDescriptor<Item>()) == sampleCount + 2, "Replay added rows")

        var later = edited.items[field]
        later.id = oldField
        later.modifiedAt = base.addingTimeInterval(900)
        later.notes = "Later edit on the old phone"
        var update = edited
        update.items = [later]
        let forwarded = try SeedLoader.remapLegacy(update, context: context)
        try require(forwarded.items.first?.id == stableField, "Later edit addressed the wrong UUID")
        _ = SnapshotMerger.apply(forwarded, context: context)
        try require(rows.first { $0.id == stableField }?.notes == later.notes, "Later edit from old peer lost")

        // Independent edits to the same historical leaf have distinct user value.
        let separate = try store()
        var left = pristine, right = edited
        let leftIndex = try index("带上雨具", in: left)
        left.items[leftIndex].notes = "Different original"
        right.items = right.items.filter { $0.id != custom.id && $0.id != sameName.id }
        var conflict = left
        conflict.items += right.items
        _ = SnapshotMerger.apply(conflict, context: separate.mainContext)
        try SeedLoader.reconcileIfNeeded(context: separate.mainContext)
        try separate.mainContext.save()
        let notes = try separate.mainContext.fetch(FetchDescriptor<Item>()).filter { $0.title == "带上雨具" }.map(\.notes)
        try require(Set(notes) == [left.items[leftIndex].notes, edited.items[field].notes], "Conflicting user edits collapsed")
        // An old peer is first encountered after permanent deletion, so none of its
        // UUIDs are in the local alias store when its full welcome tree is received.
        let cleared = try imported(), purgeContext = cleared.mainContext
        let rootToPurge = try purgeContext.fetch(FetchDescriptor<Item>()).first { $0.title == projectName }!
        ItemActions.softDelete(rootToPurge, context: purgeContext)
        try ItemActions.permanentlyDelete(rootToPurge, context: purgeContext)
        try require(try purgeContext.fetchCount(FetchDescriptor<Item>()) == 0, "Initial seed purge failed")
        let unseen = legacyPacket(from: first, at: base)
        _ = SnapshotMerger.apply(unseen, context: purgeContext)
        try require(try purgeContext.fetchCount(FetchDescriptor<Item>()) == 0, "Unseen legacy seed revived after reconciliation")
        try require(try purgeContext.fetchCount(FetchDescriptor<PurgedItem>()) == sampleCount * 2, "Old IDs did not receive purge receipts")
        try require(SnapshotMerger.apply(unseen, context: purgeContext) == 0, "Unseen legacy seed replay resurrected")
        UserDefaults.standard.removeObject(forKey: SeedLoader.flagKey)
        SeedLoader.importIfNeeded(context: purgeContext)
        try require(try purgeContext.fetchCount(FetchDescriptor<Item>()) == 0, "Empty purged library was reseeded")
        var withUser = legacyPacket(from: first, at: base)
        let oldProject = try index(projectName, in: withUser)
        var independent = withUser.items[oldProject]
        independent.id = UUID()
        independent.title = "A personal addition to the original project"
        independent.parentID = withUser.items[oldProject].id
        withUser.items.append(independent)
        _ = SnapshotMerger.apply(withUser, context: purgeContext)
        let survivors = try purgeContext.fetch(FetchDescriptor<Item>())
        try require(survivors.count == 1 && survivors[0].id == independent.id && survivors[0].parent == nil,
                    "Legacy seed purge erased independently-created user content")
        try require(SnapshotMerger.apply(withUser, context: purgeContext) == 0, "Legacy replay changed independent content")
        print("Seed tests passed: stable IDs, legacy trees, edited/deleted rows, extra children, same-name roots, replay, conflicts and permanent deletion of unseen legacy trees.")
    }

    static func index(_ title: String, in packet: SyncSnapshot) throws -> Int {
        guard let index = packet.items.firstIndex(where: { $0.title == title }) else {
            throw Failure(description: "Missing fixture: \(title)")
        }
        return index
    }

    static func main() {
        do { try run() }
        catch { print(error); exit(1) }
    }
}
