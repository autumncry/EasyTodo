import Foundation
import SwiftData
import CryptoKit

struct SeedFile: Decodable {
    struct Node: Decodable {
        let id: String
        let title: String
        let kind: Int
        let status: Int
        let notes: String?
        let startDate: Double?
        let deadline: Double?
        let tags: [String]?
        let children: [Node]?
    }
    let source: String?
    let tags: [String]
    let items: [Node]
}

/// Kept in the same store and transaction as the migrated items. Old peers continue
/// to use these IDs, including as the parents of newly created, non-seed rows.
@Model
final class LegacySeedAlias {
    var legacyID: UUID = UUID()
    var canonicalID: UUID = UUID()
    var absorbedThrough: Date = Date()

    init(_ item: Item, canonicalID: UUID) {
        self.legacyID = item.id
        self.canonicalID = canonicalID
        self.absorbedThrough = item.isInTrash ? max(item.modifiedAt, item.deletedAt ?? item.modifiedAt) : item.modifiedAt
    }
}

@MainActor
enum SeedLoader {
    static let flagKey = "easytodo.seeded.v1"
    static let initialRevision = Date(timeIntervalSince1970: 0)
    private static let bundledSeed: SeedFile? = {
        guard let url = Bundle.main.url(forResource: "seed", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeedFile.self, from: data)
    }()

    // Older development builds used a different welcome tree. Its local
    // migration template is optional; existing stores retain their UUID aliases.
    private static let legacySeed: SeedFile? = {
        guard let url = Bundle.main.url(forResource: "legacy-seed", withExtension: "json",
                                        subdirectory: "MigrationTemplates"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeedFile.self, from: data)
    }()

    // UUIDv5, with a private namespace for the stable IDs in Resources/seed.json.
    private static func stableID(_ sourceID: String) -> UUID {
        var namespace = UUID(uuidString: "FDD6511D-233F-41E9-8777-143C1A3231B4")!.uuid
        var bytes = withUnsafeBytes(of: &namespace) { Data($0) }
        bytes.append(contentsOf: sourceID.utf8)
        var id = Array(Insecure.SHA1.hash(data: bytes).prefix(16))
        id[6] = (id[6] & 0x0f) | 0x50
        id[8] = (id[8] & 0x3f) | 0x80
        return UUID(uuid: (id[0], id[1], id[2], id[3], id[4], id[5], id[6], id[7],
                           id[8], id[9], id[10], id[11], id[12], id[13], id[14], id[15]))
    }

    static func importIfNeeded(context: ModelContext) {
        guard let seed = bundledSeed else { return }
        do {
            if try context.fetchCount(FetchDescriptor<Item>()) != 0 {
                try reconcileIfNeeded(context: context)
                _ = try PurgeLedger.apply(requests: [:], incoming: [], context: context)
            } else if !UserDefaults.standard.bool(forKey: flagKey),
                      try context.fetchCount(FetchDescriptor<PurgedItem>()) == 0 {
                try insert(seed, context: context)
            }
            if context.hasChanges { try context.save() }
            UserDefaults.standard.set(true, forKey: flagKey)
        } catch {
            context.rollback()
            NSLog("EasyTodo seed import: %@", error.localizedDescription)
        }
    }

    private static func insert(_ seed: SeedFile, context: ModelContext) throws {
        var tags: [String: Tag] = [:]
        for tag in try context.fetch(FetchDescriptor<Tag>()) { tags[tag.name] = tag }
        for name in seed.tags where tags[name] == nil {
            let tag = Tag(name: name)
            tag.id = stableID("tag/" + name)
            context.insert(tag)
            tags[name] = tag
        }
        let now = Date()
        var todos: [Item] = []
        func add(_ nodes: [SeedFile.Node], parent: Item?) {
            for (index, node) in nodes.enumerated() {
                let item = Item(title: node.title, kind: ItemKind(rawValue: node.kind) ?? .todo, parent: parent)
                item.id = stableID(node.id)
                item.createdAt = now
                item.modifiedAt = initialRevision
                item.statusRaw = node.status
                if item.isCompleted { item.completionArchived = true }
                item.notes = node.notes ?? ""
                item.sortIndex = Double(index + 1) * 1024
                item.startDate = node.startDate.map(Date.init(timeIntervalSince1970:))
                item.deadline = node.deadline.map(Date.init(timeIntervalSince1970:))
                item.completedAt = node.status == 0 ? nil : now
                item.tags = (node.tags ?? []).compactMap { tags[$0] }
                context.insert(item)
                if item.kind == .todo && item.isOpen { todos.append(item) }
                add(node.children ?? [], parent: item)
            }
        }
        add(seed.items, parent: nil)
        // Preserve the three example schedules, with consistent choices on every device.
        if todos.count >= 3 {
            todos[0].startDate = now
            todos[1].startDate = now
            todos[1].isEvening = true
            todos[2].startDate = Calendar.current.date(byAdding: .day, value: 1, to: now)
        }
    }

    static func remapLegacy(_ snapshot: SyncSnapshot, context: ModelContext) throws -> SyncSnapshot {
        let aliases = try context.fetch(FetchDescriptor<LegacySeedAlias>())
        guard !aliases.isEmpty else { return snapshot }
        var byID: [UUID: LegacySeedAlias] = [:]
        for alias in aliases { byID[alias.legacyID] = alias }
        var mapped = snapshot
        mapped.items = snapshot.items.compactMap { original in
            var row = original
            if let alias = byID[row.id] {
                guard row.revision > alias.absorbedThrough else { return nil }
                row.id = alias.canonicalID
            }
            if let parent = row.parentID, let alias = byID[parent] { row.parentID = alias.canonicalID }
            return row
        }
        return mapped
    }

    private struct Match {
        let item: Item
        let oldID: UUID
        let oldParent: UUID?
        let isEdited: Bool
    }

    /// A same-name project is not evidence of an old import. Require a majority of
    /// the known tree, matched by full ancestor path and the original import batch.
    /// Ambiguous siblings, moved/renamed rows and additional children keep their IDs.
    private static func matches(root: Item, template: SeedFile.Node, order: Double) -> [(String, Match)] {
        var rows: [(String, Match)] = []
        func collect(_ item: Item, _ node: SeedFile.Node, order: Double) {
            guard item.id != stableID(node.id) else { return }
            let unchanged = item.notes == (node.notes ?? "") && item.statusRaw == node.status
                && !item.isInTrash && item.deletedAt == nil && !item.isPendingArchive
                && item.completionSource == nil && item.completionBatchID == nil
                && (node.status != ItemStatus.open.rawValue || item.completedAt == nil)
                && item.startDate == node.startDate.map(Date.init(timeIntervalSince1970:))
                && item.deadline == node.deadline.map(Date.init(timeIntervalSince1970:))
                && item.reminder == nil && !item.isSomeday && !item.isFlagged && !item.isEvening && !item.isSidebarPinned
                && item.sortIndex == order && Set(item.tags.map(\.name)) == Set(node.tags ?? [])
            rows.append((node.id, Match(item: item, oldID: item.id,
                                         oldParent: item.parent?.id, isEdited: !unchanged)))
            for (index, child) in (node.children ?? []).enumerated() {
                let candidates = item.children.filter {
                    $0.title == child.title && $0.kindRaw == child.kind
                    && abs($0.createdAt.timeIntervalSince(root.createdAt)) <= 1
                }
                if candidates.count == 1 { collect(candidates[0], child, order: Double(index + 1) * 1024) }
            }
        }
        func count(_ node: SeedFile.Node) -> Int {
            1 + (node.children ?? []).reduce(0) { $0 + count($1) }
        }
        // The root's original welcome text is a second anchor independent of its name.
        guard root.notes == (template.notes ?? ""), root.kindRaw == template.kind else { return [] }
        collect(root, template, order: order)
        return rows.count > count(template) / 2 ? rows : []
    }

    static func reconcileIfNeeded(context: ModelContext) throws {
        for seed in [bundledSeed, legacySeed].compactMap({ $0 }) {
            try reconcile(seed, context: context)
        }
    }

    private static func reconcile(_ seed: SeedFile, context: ModelContext) throws {
        for (index, template) in seed.items.enumerated() {
            let title = template.title
            let canonicalID = stableID(template.id)
            let descriptor = FetchDescriptor<Item>(predicate: #Predicate {
                $0.parent == nil && $0.title == title && $0.id != canonicalID
            })
            let roots = try context.fetch(descriptor)
            guard !roots.isEmpty else { continue }
            let candidates = roots.flatMap { matches(root: $0, template: template, order: Double(index + 1) * 1024) }
            guard !candidates.isEmpty else { continue }
            let grouped = Dictionary(grouping: candidates, by: { $0.0 })
            var canonical: [UUID: Item] = [:]
            for row in try context.fetch(FetchDescriptor<Item>()) { canonical[row.id] = row }
            var accepted: Set<UUID> = []
            var retired: [(Item, Item)] = []

            func fold(_ node: SeedFile.Node) {
                let id = stableID(node.id)
                let eligible = (grouped[node.id] ?? []).map(\.1).filter {
                    $0.oldParent.map(accepted.contains) ?? true
                }.sorted { $0.oldID.uuidString < $1.oldID.uuidString }
                guard let first = eligible.first else { return }
                let edits = eligible.filter(\.isEdited)
                // Keep divergent edited copies independent. A single identifiable
                // edit (including an old tombstone) takes precedence over the template.
                let elected = edits.first ?? first
                let destination = canonical[id] ?? elected.item
                let adoptEdit = canonical[id] == nil || destination.modifiedAt == initialRevision
                let folded = eligible.filter { !$0.isEdited || ($0.oldID == elected.oldID && adoptEdit) }
                for match in folded {
                    context.insert(LegacySeedAlias(match.item, canonicalID: id))
                    accepted.insert(match.oldID)
                    if match.item !== destination { retired.append((match.item, destination)) }
                }
                if canonical[id] == nil {
                    destination.id = id
                    if !elected.isEdited { destination.modifiedAt = initialRevision }
                } else if elected.isEdited && adoptEdit {
                    copyEdits(from: elected.item, to: destination)
                }
                for child in node.children ?? [] { fold(child) }
            }
            fold(template)
            // The model cascades on delete. Detach every surviving descendant
            // before deleting any duplicate, including ambiguous or user-created rows.
            for (old, replacement) in retired {
                for child in Array(old.children) { child.parent = replacement }
            }
            for (old, _) in retired { context.delete(old) }
        }
    }

    private static func copyEdits(from old: Item, to item: Item) {
        item.notes = old.notes
        item.statusRaw = old.statusRaw
        item.createdAt = old.createdAt
        item.modifiedAt = old.modifiedAt
        item.completedAt = old.completedAt
        item.completionArchived = old.completionArchived
        item.completionSource = old.completionSource
        item.completionBatchID = old.completionBatchID
        item.startDate = old.startDate
        item.deadline = old.deadline
        item.reminder = old.reminder
        item.isSomeday = old.isSomeday
        item.isFlagged = old.isFlagged
        item.isSidebarPinned = old.isSidebarPinned
        item.isEvening = old.isEvening
        item.sortIndex = old.sortIndex
        item.isDeleted = old.isInTrash
        item.deletedAt = old.isInTrash ? (old.deletedAt ?? old.modifiedAt) : nil
        item.tags = old.tags
    }
}
