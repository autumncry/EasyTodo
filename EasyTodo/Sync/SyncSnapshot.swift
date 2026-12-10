import Foundation
import SwiftData
#if os(iOS)
import UIKit
#endif

struct SyncItem: Codable, Equatable {
    var id: UUID
    var title: String
    var notes: String
    var kind: Int
    var status: Int
    var createdAt: Date
    var modifiedAt: Date
    var completedAt: Date?
    var startDate: Date?
    var deadline: Date?
    var reminder: Date?
    var isSomeday: Bool
    var isPinned: Bool
    var sortIndex: Double
    var isDeleted: Bool
    var deletedAt: Date?
    var parentID: UUID?
    var tagNames: [String]

    // Retain the original ISO-8601 fields so existing app versions can read our packets.
    var isEvening: Bool?
    var preciseModifiedAt: Double?
    var preciseDeletedAt: Double?
    var sidebarPinned: Bool?
    var isPurged: Bool?
    var completionArchived: Bool?
    var completionSource: String?
    var completionBatchID: UUID?
    var preciseCompletedAt: Double?

    func applyCompletion(to item: Item) {
        let date = preciseCompletedAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? completedAt
        // Old clients send only a whole-second date. A title edit from them must not
        // turn the same pending completion into archived or strip its recorded origin.
        let sameLegacyEvent = completionArchived == nil && item.isCompleted &&
            status == ItemStatus.completed.rawValue &&
            date.map { floor($0.timeIntervalSinceReferenceDate) } ==
            item.completedAt.map { floor($0.timeIntervalSinceReferenceDate) }
        item.statusRaw = status
        guard !sameLegacyEvent else { return }
        item.completedAt = status == ItemStatus.open.rawValue ? nil : date
        item.completionArchived = item.isCompleted ? completionArchived : nil
        item.completionSource = item.isCompleted ? completionSource : nil
        item.completionBatchID = item.isCompleted ? completionBatchID : nil
    }

    var deletionDate: Date? {
        preciseDeletedAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? deletedAt
    }

    var revision: Date {
        let edit = preciseModifiedAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? modifiedAt
        // Old versions recorded the deletion time without bumping modifiedAt.
        return isDeleted ? max(edit, deletionDate ?? edit) : edit
    }
}

struct SyncSnapshot: Codable {
    var deviceName: String
    var sentAt: Date
    var tags: [String]
    var items: [SyncItem]
    // Set only for a complete snapshot from a build enforcing the current local depth limit.
    var hierarchyLimit: Int?
}

enum SnapshotCodec {
    @MainActor
    static func make(context: ModelContext) throws -> SyncSnapshot {
        let items = try context.fetch(FetchDescriptor<Item>())
        let receipts = try context.fetch(FetchDescriptor<PurgedItem>())
        let forbidden = Set(receipts.map(\.id))
        var snapshot = make(from: items.filter { !forbidden.contains($0.id) })
        let reusable = try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.sharesWhenUnused }))
        snapshot.tags = TaskTags.unique(snapshot.tags + reusable.map(\.name)).sorted()
        snapshot.hierarchyLimit = ItemActions.maximumListDepth
        for receipt in receipts {
            // Older builds decode this as a scrubbed entry in their trash.
            let stamp = receipt.removedAt
            snapshot.items.append(SyncItem(
                id: receipt.id, title: "", notes: "", kind: ItemKind.todo.rawValue, status: ItemStatus.open.rawValue,
                createdAt: stamp, modifiedAt: stamp, isSomeday: false, isPinned: false, sortIndex: 0,
                isDeleted: true, deletedAt: stamp, tagNames: [], isEvening: false,
                preciseModifiedAt: stamp.timeIntervalSinceReferenceDate,
                preciseDeletedAt: stamp.timeIntervalSinceReferenceDate, sidebarPinned: false, isPurged: true
            ))
        }
        return snapshot
    }

    static func make(from items: [Item]) -> SyncSnapshot {
        let mapped = items.map(record)
        let tags = TaskTags.unique(items.flatMap { $0.tags.map(\.name) })
        return SyncSnapshot(deviceName: SnapshotCodec.deviceName,
                            sentAt: Date(),
                            tags: Array(tags).sorted(),
                            items: mapped)
    }

    static func record(_ item: Item) -> SyncItem {
        SyncItem(id: item.id,
                 title: item.title,
                 notes: item.notes,
                 kind: item.kindRaw,
                 status: item.statusRaw,
                 createdAt: item.createdAt,
                 modifiedAt: item.modifiedAt,
                 completedAt: item.completedAt,
                 startDate: item.startDate,
                 deadline: item.deadline,
                 reminder: item.reminder,
                 isSomeday: item.isSomeday,
                 isPinned: item.isFlagged,
                 sortIndex: item.sortIndex,
                 isDeleted: item.isInTrash,
                 deletedAt: item.deletedAt,
                 parentID: item.parent?.id,
                 tagNames: TaskTags.unique(item.tags.map(\.name)).sorted(),
                 isEvening: item.isEvening,
                 preciseModifiedAt: item.modifiedAt.timeIntervalSinceReferenceDate,
                 preciseDeletedAt: item.deletedAt?.timeIntervalSinceReferenceDate,
                 sidebarPinned: item.isSidebarPinned,
                 completionArchived: item.isCompleted ? (item.completionArchived ?? true) : nil,
                 completionSource: item.completionSource,
                 completionBatchID: item.completionBatchID,
                 preciseCompletedAt: item.completedAt?.timeIntervalSinceReferenceDate)
    }

    static var deviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    static func encode(_ snapshot: SyncSnapshot) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(snapshot)
    }

    static func decode(_ data: Data) -> SyncSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SyncSnapshot.self, from: data)
    }
}

enum SnapshotMerger {
    /// 按 uuid 做 last-writer-wins 合并，返回新增/更新的条目数
    @discardableResult
    @MainActor
    static func apply(_ snapshot: SyncSnapshot, context: ModelContext) -> Int {
        do {
            return try merge(snapshot, context: context)
        } catch {
            context.rollback()
            NSLog("EasyTodo: could not merge snapshot: %@", error.localizedDescription)
            return 0
        }
    }

    @MainActor
    private static func merge(_ incoming: SyncSnapshot, context: ModelContext) throws -> Int {
        let snapshot = try SeedLoader.remapLegacy(incoming, context: context)
        let purges = try PurgeLedger.apply(requests: [:], incoming: incoming.items, context: context)
        let existing = try context.fetch(FetchDescriptor<Item>())
        var byID: [UUID: Item] = [:]
        for item in existing { byID[item.id] = item }
        let original = byID.mapValues { ParentLink(parent: $0.parent?.id, kind: $0.kind) }

        var catalog = try TaskTags(context: context)
        let assignedNames = Set(incoming.items.flatMap(\.tagNames).map(TaskTags.key))
        // Only names explicitly advertised without an item are standalone labels.
        let standalone = incoming.tags.filter { !assignedNames.contains(TaskTags.key($0)) }
        var catalogChanged = false
        for tag in catalog.resolve(standalone, context: context) where !tag.sharesWhenUnused {
            tag.sharesWhenUnused = true
            catalogChanged = true
        }

        var changed = purges.changes
        var pendingParents: [(Item, UUID)] = []

        // Legacy seed aliases may map more than one wire record onto a single UUID.
        let winners = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            outranks(second, first) ? second : first
        })
        for incoming in winners.values where purges.dates[incoming.id] == nil && incoming.isPurged != true {
            var remote = incoming
            if let parent = remote.parentID, let deletedAt = purges.dates[parent] {
                // An independently restored or offline-created live child has no purge
                // receipt of its own. Keep it, even if its old parent has since gone.
                if let local = byID[remote.id], local.modifiedAt > remote.revision { continue }
                var visited = Set<UUID>()
                while let id = remote.parentID, purges.dates[id] != nil, visited.insert(id).inserted {
                    remote.parentID = winners[id]?.parentID
                }
                if let id = remote.parentID, purges.dates[id] != nil { remote.parentID = nil }
                let stamp = PurgeLedger.nextRevision(after: max(remote.revision, deletedAt))
                remote.modifiedAt = stamp
                remote.preciseModifiedAt = stamp.timeIntervalSinceReferenceDate
            }
            let item: Item
            if let local = byID[remote.id] {
                guard shouldApply(remote, to: local) else { continue }
                item = local
            } else {
                item = Item()
                item.id = remote.id
                context.insert(item)
                byID[remote.id] = item
            }

            item.title = remote.title
            item.notes = remote.notes
            item.kindRaw = remote.kind
            remote.applyCompletion(to: item)
            item.createdAt = remote.createdAt
            item.startDate = remote.startDate
            item.deadline = remote.deadline
            item.reminder = remote.reminder
            item.isSomeday = remote.isSomeday
            if let evening = remote.isEvening { item.isEvening = evening }
            item.isFlagged = remote.isPinned
            if let pinned = remote.sidebarPinned { item.isSidebarPinned = pinned }
            item.sortIndex = remote.sortIndex
            item.isDeleted = remote.isDeleted
            item.deletedAt = remote.deletionDate
            item.modifiedAt = remote.revision
            if let pid = remote.parentID { pendingParents.append((item, pid)) }
            else { item.parent = nil }
            item.tags = catalog.resolve(remote.tagNames, context: context)
            changed += 1
        }

        if !pendingParents.isEmpty {
            mergeParents(pendingParents, items: byID, original: original, remote: winners, limit: snapshot.hierarchyLimit)
        }

        if changed > 0 {
            try SeedLoader.reconcileIfNeeded(context: context)
            // A previously unknown legacy seed tree can acquire canonical IDs during migration.
            if !purges.dates.isEmpty {
                let migrated = try PurgeLedger.apply(requests: [:], incoming: [], context: context)
                changed += migrated.changes
            }
        }
        if changed > 0 || catalogChanged { try context.save() }
        return changed > 0 ? changed : (catalogChanged ? 1 : 0)
    }

    private struct ParentLink: Equatable {
        var parent: UUID?
        var kind: ItemKind
    }

    private static func mergeParents(_ pending: [(Item, UUID)], items: [UUID: Item],
                                     original: [UUID: ParentLink], remote: [UUID: SyncItem], limit: Int?) {
        var graph = items.mapValues { ParentLink(parent: $0.parent?.id, kind: $0.kind) }
        for (item, parentID) in pending where items[parentID] != nil { graph[item.id]?.parent = parentID }
        let changed = graph.keys.filter { original[$0] != graph[$0] }.sorted { $0.uuidString < $1.uuidString }
        guard !changed.isEmpty else { return }

        // Simultaneous A→B and B→A moves can form a cycle even if each device's tree
        // was valid. Cut the same edge on both sides and outrank a replay of the invalid graph.
        var settled = Set<UUID>()
        for start in changed {
            var offsets: [UUID: Int] = [:]
            var path: [UUID] = []
            var next: UUID? = start
            while let id = next, !settled.contains(id) {
                if let firstIndex = offsets[id] {
                    let cycle = path[firstIndex...]
                    if let cut = cycle.min(by: { $0.uuidString < $1.uuidString }) {
                        graph[cut]?.parent = nil
                        stampRepair(cut, path: Array(cycle), items: items)
                    }
                    break
                }
                offsets[id] = path.count
                path.append(id)
                next = graph[id]?.parent
            }
            settled.formUnion(path)
        }

        if limit == ItemActions.maximumListDepth {
            let other = remote.mapValues { ParentLink(parent: $0.parentID, kind: ItemKind(rawValue: $0.kind) ?? .todo) }
            resolveConcurrentDepth(in: &graph, original: original, other: other, items: items)
        }

        // Unlink moves first. Applying reparent operations in wire order can transiently
        // create a cycle in SwiftData even when the final graph is acyclic.
        let moved = items.values.filter { $0.parent?.id != graph[$0.id]?.parent }
        for item in moved { item.parent = nil }
        for item in moved {
            if let id = graph[item.id]?.parent { item.parent = items[id] }
        }
    }

    private static func path(from id: UUID, in graph: [UUID: ParentLink]) -> (ids: [UUID], depth: Int)? {
        var seen = Set<UUID>()
        var ids: [UUID] = []
        var depth = 0
        var next: UUID? = id
        while let current = next {
            guard seen.insert(current).inserted, let link = graph[current] else { return nil }
            ids.append(current)
            depth += link.kind.listDepthContribution
            next = link.parent
        }
        return (ids, depth)
    }

    private static func stampRepair(_ id: UUID, path: [UUID], items: [UUID: Item]) {
        if let latest = path.compactMap({ items[$0]?.modifiedAt }).max() {
            items[id]?.modifiedAt = PurgeLedger.nextRevision(after: latest)
        }
    }

    /// Never truncate a historical tree. A conflict is proven only if the exact
    /// node has complete, legal ancestry on both sides and only the merged path exceeds five.
    private static func resolveConcurrentDepth(in graph: inout [UUID: ParentLink],
                                               original: [UUID: ParentLink], other: [UUID: ParentLink],
                                               items: [UUID: Item]) {
        let limit = ItemActions.maximumListDepth
        for id in graph.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let localDepth = path(from: id, in: original)?.depth, localDepth <= limit,
                  let peerDepth = path(from: id, in: other)?.depth, peerDepth <= limit else { continue }
            while let joined = path(from: id, in: graph), joined.depth > limit {
                // Reuse a parent actually observed on one side. Prefer undoing the older
                // competing move, and require every candidate correction to reduce depth.
                let choices = joined.ids.filter { node in
                    guard let left = original[node], let right = other[node], let result = graph[node] else { return false }
                    return left.kind == right.kind && left.parent != right.parent && result.parent != nil
                }.sorted { left, right in
                    let a = items[left]!.modifiedAt, b = items[right]!.modifiedAt
                    return a == b ? left.uuidString < right.uuidString : a < b
                }
                var resolved = false
                for node in choices {
                    let before = graph[node]?.parent
                    let left = original[node]?.parent, right = other[node]?.parent
                    guard before == left || before == right else { continue }
                    graph[node]?.parent = before == left ? right : left
                    if let after = path(from: id, in: graph), after.depth < joined.depth {
                        stampRepair(node, path: joined.ids, items: items)
                        resolved = true
                        break
                    }
                    graph[node]?.parent = before
                }
                if !resolved { break }
            }
        }
    }

    private static func shouldApply(_ remote: SyncItem, to local: Item) -> Bool {
        let localRevision = local.isInTrash ? max(local.modifiedAt, local.deletedAt ?? local.modifiedAt) : local.modifiedAt
        if remote.revision != localRevision { return remote.revision > localRevision }
        return outranks(remote, SnapshotCodec.record(local))
    }

    private static func outranks(_ candidate: SyncItem, _ other: SyncItem) -> Bool {
        if candidate.revision != other.revision { return candidate.revision > other.revision }
        if candidate.isDeleted != other.isDeleted { return candidate.isDeleted }
        if (candidate.preciseModifiedAt != nil) != (other.preciseModifiedAt != nil) {
            // An old client cannot order another edit within the same rounded second.
            return candidate.preciseModifiedAt != nil
        }
        if candidate == other { return false }
        var candidate = candidate, other = other
        candidate.tagNames = TaskTags.unique(candidate.tagNames).map(TaskTags.key).sorted()
        other.tagNames = TaskTags.unique(other.tagNames).map(TaskTags.key).sorted()
        if candidate == other { return false }

        // Equal-time content conflicts must pick the same winner in both directions.
        // Compare the wire representation so the legacy date precision is respected.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let current = try? encoder.encode(other),
              let incoming = try? encoder.encode(candidate) else { return false }
        return current.lexicographicallyPrecedes(incoming)
    }
}


/// Permanent deletion dominates concurrent edits. Receipts follow both the local tree
/// and children reported later by an offline peer. Aliases never carry user content.
@MainActor
enum PurgeLedger {
    nonisolated static func nextRevision(after date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate) + 1)
    }

    static func apply(requests: [UUID: Date], incoming: [SyncItem], context: ModelContext) throws -> (dates: [UUID: Date], changes: Int) {
        let receipts = try context.fetch(FetchDescriptor<PurgedItem>())
        var dates = Dictionary(receipts.map { ($0.id, $0.removedAt) }, uniquingKeysWith: max)
        for (id, date) in requests { dates[id] = max(dates[id] ?? date, date) }
        for row in incoming where row.isPurged == true {
            let date = row.revision
            dates[row.id] = max(dates[row.id] ?? date, date)
        }
        guard !dates.isEmpty else { return ([:], 0) }

        let local = try context.fetch(FetchDescriptor<Item>())
        var edges: [UUID: Set<UUID>] = [:]
        var revisions: [UUID: Date] = [:]
        var parents: [UUID: UUID] = [:]
        for item in local {
            if item.isInTrash { parents[item.id] = item.parent?.id }
            revisions[item.id] = item.isInTrash ? max(item.modifiedAt, item.deletedAt ?? item.modifiedAt) : item.modifiedAt
        }
        for row in incoming where row.isPurged != true {
            // A legacy app can echo our blank trash placeholder without the new field.
            if row.isDeleted && row.title.isEmpty && row.notes.isEmpty && row.tagNames.isEmpty { continue }
            let revision = row.revision
            if revisions[row.id] == nil || revision > revisions[row.id]! {
                parents[row.id] = row.isDeleted ? row.parentID : nil
                revisions[row.id] = revision
            }
        }
        for (child, parent) in parents { edges[parent, default: []].insert(child) }
        for alias in try context.fetch(FetchDescriptor<LegacySeedAlias>()) {
            edges[alias.canonicalID, default: []].insert(alias.legacyID)
            edges[alias.legacyID, default: []].insert(alias.canonicalID)
        }

        var pending = Array(dates.keys)
        while let id = pending.popLast() {
            var date = dates[id]!
            if let revision = revisions[id], revision >= date {
                // A legacy peer may have edited while offline. Make the scrubbed row
                // strictly newer even after its decoder truncates to the nearest second.
                date = nextRevision(after: revision)
                dates[id] = date
            }
            for child in edges[id] ?? [] where dates[child] == nil || dates[child]! < date {
                dates[child] = date
                pending.append(child)
            }
        }

        let stored = Dictionary(receipts.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            a.removedAt >= b.removedAt ? a : b
        })
        var changes = 0
        for (id, date) in dates {
            if let receipt = stored[id] {
                guard date > receipt.removedAt else { continue }
                receipt.removedAt = date
            } else {
                context.insert(PurgedItem(id: id, removedAt: date))
            }
            changes += 1
        }
        let erased = local.filter { dates[$0.id] != nil }
        // Restore can leave a live child inside a trashed branch. Rehome it before
        // SwiftData cascades, and give that move a revision older clients will accept.
        let survivors = local.filter { dates[$0.id] == nil && $0.parent.flatMap { dates[$0.id] } != nil }
        for item in survivors {
            var parent = item.parent
            var stamp = item.modifiedAt
            var visited = Set<UUID>()
            while let node = parent, let deletedAt = dates[node.id], visited.insert(node.id).inserted {
                stamp = max(stamp, deletedAt)
                parent = node.parent
            }
            item.parent = parent.flatMap { dates[$0.id] == nil ? $0 : nil }
            item.modifiedAt = nextRevision(after: stamp)
        }
        for item in erased { item.parent = nil }
        for item in erased {
            item.tags.removeAll()
            context.delete(item)
        }
        return (dates, changes + erased.count + survivors.count)
    }
}
