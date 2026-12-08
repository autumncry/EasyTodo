import Foundation
import SwiftData

enum ItemActions {
    static let maximumListDepth = 5

    enum HierarchyError: LocalizedError {
        case depthLimit, invalidParent
        var errorDescription: String? {
            switch self {
            case .depthLimit: return "待办、标题和检查项合计最多支持五级。请选择较浅的上级条目。"
            case .invalidParent: return "当前条目无法容纳子项。"
            }
        }
    }

    static func validateAddition(_ kind: ItemKind, under parent: Item?, withChecklist: Bool = false) throws {
        if let parent {
            guard !parent.isInTrash, parent.kind.canContainChildren, accepts(kind, under: parent) else {
                throw HierarchyError.invalidParent
            }
        }
        guard let depth = Item.depth(through: parent) else { throw HierarchyError.invalidParent }
        let addedDepth = kind.listDepthContribution + (withChecklist ? 1 : 0)
        guard depth + addedDepth <= maximumListDepth else { throw HierarchyError.depthLimit }
    }

    static func canAdd(_ kind: ItemKind, under parent: Item?, withChecklist: Bool = false) -> Bool {
        (try? validateAddition(kind, under: parent, withChecklist: withChecklist)) != nil
    }

    @discardableResult
    static func add(title: String, kind: ItemKind = .todo, parent: Item?, context: ModelContext) throws -> Item {
        let parent = nearestContainer(for: kind, startingAt: parent)
        try validateAddition(kind, under: parent)
        if context.hasChanges { try context.save() }
        let siblings: [Item]
        if let parent {
            siblings = parent.liveChildren
        } else {
            let roots = FetchDescriptor<Item>(predicate: #Predicate { $0.parent == nil })
            siblings = try context.fetch(roots).filter { !$0.isInTrash }
        }
        let maxIndex = siblings.map(\.sortIndex).max() ?? 0
        reopenAncestors(startingAt: parent)
        let item = Item(title: title, kind: kind, parent: parent)
        item.sortIndex = maxIndex + 1024
        context.insert(item)
        parent?.touch()
        do {
            try context.save()
            return item
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Returns only the *newly completed descendants*, excluding the tapped row.
    @discardableResult
    static func toggle(_ item: Item, context: ModelContext, source: String? = nil) throws -> Int {
        guard !item.isInTrash else { return 0 }
        if context.hasChanges { try context.save() }
        do {
            var descendants = 0
            if item.status == .open {
                let date = Date()
                let batch = UUID()
                visitSubtree(item) { node in
                    guard node.status == .open else { return }
                    node.status = .completed
                    node.completedAt = date
                    node.completionArchived = false
                    node.completionSource = source
                    node.completionBatchID = batch
                    node.touch()
                    if node.id != item.id { descendants += 1 }
                }
            } else {
                if let batch = item.completionBatchID {
                    // A child completed separately, even in the same second, has a different batch.
                    visitSubtree(item) { node in
                        if node.isCompleted && node.completionBatchID == batch { reopen(node) }
                    }
                }
                reopenAncestors(startingAt: item)
            }
            try context.save()
            return descendants
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Traverse the persisted hierarchy even when the UI hides an archived intermediate row.
    private static func visitSubtree(_ root: Item, visit: (Item) -> Void) {
        var pending = [root]
        var visited = Set<UUID>()
        while let node = pending.popLast() {
            guard !node.isInTrash, visited.insert(node.id).inserted else { continue }
            visit(node)
            pending.append(contentsOf: node.children)
        }
    }

    private static func reopen(_ item: Item) {
        item.status = .open
        item.completedAt = nil
        item.completionArchived = nil
        item.completionSource = nil
        item.completionBatchID = nil
        item.touch()
    }

    /// Participates in the caller's transaction. Reopen ancestors only, never siblings.
    static func reopenAncestors(startingAt item: Item?) {
        var current = item
        var visited = Set<UUID>()
        while let node = current, !node.isInTrash, visited.insert(node.id).inserted {
            if node.status != .open { reopen(node) }
            current = node.parent
        }
    }

    @discardableResult
    static func archiveCompleted(context: ModelContext) throws -> Int {
        if context.hasChanges { try context.save() }
        let pending = try context.fetch(FetchDescriptor<Item>()).filter(\.isPendingArchive)
        guard !pending.isEmpty else { return 0 }
        do {
            for item in pending {
                item.completionArchived = true
                item.touch()
            }
            try context.save()
            return pending.count
        } catch {
            context.rollback()
            throw error
        }
    }

    static func toggleFlag(_ item: Item, context: ModelContext) {
        item.isFlagged.toggle()
        item.touch()
        try? context.save()
    }

    /// 今天 / 今晚 / 明天 / 清除
    static func schedule(_ item: Item, bucket: ScheduleBucket, context: ModelContext) {
        let cal = Calendar.current
        switch bucket {
        case .today:
            item.startDate = Date(); item.isEvening = false; item.isSomeday = false
        case .evening:
            item.startDate = Date(); item.isEvening = true; item.isSomeday = false
        case .tomorrow:
            item.startDate = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))
            item.isEvening = false; item.isSomeday = false
        case .someday:
            item.startDate = nil; item.isEvening = false; item.isSomeday = true
        case .clear:
            item.startDate = nil; item.isEvening = false; item.isSomeday = false
        }
        item.touch()
        try? context.save()
    }

    static func softDelete(_ item: Item, context: ModelContext) {
        guard !item.isInTrash else { return }
        let removedAt = Date()
        func remove(_ node: Item) {
            let children = node.liveChildren
            node.isDeleted = true
            node.deletedAt = removedAt
            node.touch()
            for child in children { remove(child) }
        }
        remove(item)
        try? context.save()
    }

    static func restore(_ item: Item, context: ModelContext) {
        guard item.isInTrash else { return }
        let removedAt = item.deletedAt
        func recover(_ node: Item) {
            node.touch()
            node.isDeleted = false
            node.deletedAt = nil
            // Children already in the trash before their parent was deleted stay there.
            for child in node.children where child.isInTrash && removedAt != nil && child.deletedAt == removedAt {
                recover(child)
            }
        }
        recover(item)
        try? context.save()
    }

    @MainActor
    static func permanentlyDelete(_ item: Item, context: ModelContext) throws {
        guard item.isInTrash else { return }
        try purge([item], context: context)
    }

    @MainActor
    static func emptyTrash(context: ModelContext) throws {
        let items = try context.fetch(FetchDescriptor<Item>()).filter(\.isInTrash)
        try purge(items, context: context)
    }

    @MainActor
    private static func purge(_ items: [Item], context: ModelContext) throws {
        guard !items.isEmpty else { return }
        if context.hasChanges { try context.save() }
        // Previous builds compare whole-second ISO timestamps with strict greater-than.
        let stamp = PurgeLedger.nextRevision(after: Date())
        let requests = Dictionary(items.map { ($0.id, stamp) }, uniquingKeysWith: max)
        do {
            _ = try PurgeLedger.apply(requests: requests, incoming: [], context: context)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func accepts(_ kind: ItemKind, under parent: Item?) -> Bool {
        guard let parent else { return true }
        switch kind {
        case .area: return false
        case .project: return parent.kind == .area && !parent.isInTrash
        default: return true
        }
    }

    private static func nearestContainer(for kind: ItemKind, startingAt candidate: Item?) -> Item? {
        var current = candidate
        var visited = Set<UUID>()
        while let node = current, visited.insert(node.id).inserted {
            if accepts(kind, under: node) { return node }
            current = node.parent
        }
        return nil
    }

    static func canReparent(_ item: Item, to newParent: Item?) -> Bool {
        guard accepts(item.kind, under: newParent) else { return false }
        if let newParent, newParent.isInTrash || !newParent.kind.canContainChildren { return false }
        guard let targetDepth = Item.depth(through: newParent, excluding: item.id) else { return false }
        if item.parent?.id == newParent?.id { return true }
        // Moving shallower lowers the depth of every descendant. This lets a legacy
        // tree be corrected gradually even when its deepest leaf is still past five.
        if let previous = Item.depth(through: item.parent), targetDepth < previous { return true }
        var pending = [(item, targetDepth + item.kind.listDepthContribution)]
        var visited = Set<UUID>()
        while let (node, depth) = pending.popLast() {
            guard depth <= maximumListDepth, visited.insert(node.id).inserted else { return false }
            // Archived and trashed descendants still have a place in this tree.
            for child in node.children { pending.append((child, depth + child.kind.listDepthContribution)) }
        }
        return true
    }

    private static func indentTarget(for item: Item, context: ModelContext) -> Item? {
        let siblings: [Item]
        if let parent = item.parent {
            siblings = parent.liveChildren
        } else if item.kind == .project {
            let top = FetchDescriptor<Item>(predicate: #Predicate { $0.parent == nil })
            siblings = ((try? context.fetch(top)) ?? []).filter { !$0.isInTrash }
        } else {
            return nil
        }
        let ordered = siblings.sorted {
            $0.sortIndex == $1.sortIndex ? $0.id.uuidString < $1.id.uuidString : $0.sortIndex < $1.sortIndex
        }
        guard let index = ordered.firstIndex(where: { $0.id == item.id }), index > 0 else { return nil }
        let previous = ordered[index - 1]
        return previous.kind != .checklist && canReparent(item, to: previous) ? previous : nil
    }

    static func canIndent(_ item: Item, context: ModelContext) -> Bool {
        indentTarget(for: item, context: context) != nil
    }

    static func indent(_ item: Item, context: ModelContext) {
        guard let target = indentTarget(for: item, context: context) else { return }
        reparent(item, to: target, context: context)
    }

    static func outdent(_ item: Item, context: ModelContext) {
        guard let parent = item.parent else { return }
        let destination = nearestContainer(for: item.kind, startingAt: parent.parent)
        guard canReparent(item, to: destination) else { return }
        if item.isOpen { reopenAncestors(startingAt: destination) }
        item.parent = destination
        item.sortIndex = parent.sortIndex + 1
        item.touch()
        try? context.save()
    }

    static func move(_ item: Item, up: Bool, context: ModelContext) {
        _ = try? ItemOrdering.move(item, up: up, context: context)
    }

    static func reparent(_ item: Item, to newParent: Item?, context: ModelContext) {
        guard canReparent(item, to: newParent) else { return }
        if item.isOpen { reopenAncestors(startingAt: newParent) }
        item.parent = newParent
        item.sortIndex = ((newParent?.liveChildren ?? []).map(\.sortIndex).max() ?? 0) + 1024
        item.touch()
        try? context.save()
    }

    static func addTag(named name: String, to item: Item, allTags: [Tag], context: ModelContext) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let existing = allTags.first(where: { $0.name == trimmed }) {
            if !item.tags.contains(where: { $0.id == existing.id }) { item.tags.append(existing) }
        } else {
            let tag = Tag(name: trimmed)
            context.insert(tag)
            item.tags.append(tag)
        }
        item.touch()
        try? context.save()
    }

    @discardableResult
    static func addChecklistItem(to item: Item, title: String, context: ModelContext) -> Bool {
        guard canAdd(.checklist, under: item) else { return false }
        if context.hasChanges {
            do { try context.save() }
            catch { return false }
        }
        let existing = item.children.filter { $0.kind == .checklist && !$0.isInTrash }
        reopenAncestors(startingAt: item)
        let child = Item(title: title, kind: .checklist, parent: item)
        child.sortIndex = (existing.map(\.sortIndex).max() ?? 0) + 1024
        context.insert(child)
        item.touch()
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            return false
        }
    }
}

enum ScheduleBucket: String, CaseIterable, Identifiable {
    case today, evening, tomorrow, someday, clear
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "今天"
        case .evening: return "今晚"
        case .tomorrow: return "明天"
        case .someday: return "某天"
        case .clear: return "清除日程"
        }
    }
}
