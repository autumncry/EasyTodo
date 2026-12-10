import Foundation
import SwiftData

struct SidebarOrganization {
    enum RenameError: LocalizedError {
        case emptyName, unavailable

        var errorDescription: String? {
            switch self {
            case .emptyName: return "请输入名称。"
            case .unavailable: return "该项目或区域已不可用。"
            }
        }
    }

    static func rename(_ item: Item, to name: String, context: ModelContext) throws {
        guard item.modelContext === context, !item.isInTrash, item.kind == .project || item.kind == .area else {
            throw RenameError.unavailable
        }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw RenameError.emptyName }
        guard item.title != value else { return }
        let original = (item.title, item.modifiedAt)
        item.editText(\.title, to: value)
        do { try context.save() }
        catch {
            (item.title, item.modifiedAt) = original
            throw error
        }
    }

    enum Destination: Equatable {
        case before(UUID)
        case after(UUID)
        case endOf(UUID?)   // nil is the root
    }

    let items: [Item]

    func area(of item: Item) -> Item? {
        guard item.kind == .project else { return nil }
        // Older builds allowed projects inside other kinds of nodes.
        var ancestor = item.parent
        var seen = Set<UUID>()
        while let node = ancestor, seen.insert(node.id).inserted {
            if node.kind == .area { return node.isInTrash ? nil : node }
            ancestor = node.parent
        }
        return nil
    }

    func children(of area: Item?) -> [Item] {
        items.filter { item in
            guard !item.isInTrash, item.kind == .project || item.kind == .area else { return false }
            return self.area(of: item)?.id == area?.id
        }.sorted {
            if $0.isSidebarPinned != $1.isSidebarPinned { return $0.isSidebarPinned }
            if $0.sortIndex != $1.sortIndex { return $0.sortIndex < $1.sortIndex }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func adjacent(to item: Item, direction: Int) -> Destination? {
        let siblings = children(of: area(of: item)).filter { $0.isSidebarPinned == item.isSidebarPinned }
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else { return nil }
        let next = index + direction
        guard siblings.indices.contains(next) else { return nil }
        return direction < 0 ? .before(siblings[next].id) : .after(siblings[next].id)
    }

    private struct Position {
        let parent: Item?
        let siblings: [Item]    // Same pin group, excluding the item being moved.
        let index: Int
    }

    private func position(for item: Item, at destination: Destination) -> Position? {
        guard !item.isInTrash, item.kind == .area || item.kind == .project else { return nil }
        let parent: Item?
        let anchor: Item?
        switch destination {
        case .endOf(let id):
            anchor = nil
            if let id {
                guard let area = items.first(where: { $0.id == id && $0.kind == .area && !$0.isInTrash })
                else { return nil }
                parent = area
            } else { parent = nil }
        case .before(let id), .after(let id):
            guard id != item.id, let node = items.first(where: { $0.id == id && !$0.isInTrash }),
                  node.kind == .area || node.kind == .project else { return nil }
            anchor = node
            parent = area(of: node)
        }
        guard item.kind != .area || parent == nil, ItemActions.canReparent(item, to: parent) else { return nil }
        if let parent {
            var cursor: Item? = parent
            var visited = Set<UUID>()
            while let node = cursor {
                guard node.id != item.id, visited.insert(node.id).inserted else { return nil }
                cursor = node.parent
            }
        }
        let level = children(of: parent).filter { $0.id != item.id }
        let group = level.filter { $0.isSidebarPinned == item.isSidebarPinned }
        var index = group.endIndex
        if let anchor, let position = level.firstIndex(where: { $0.id == anchor.id }) {
            let slot = destination == .before(anchor.id) ? position : position + 1
            let pinnedCount = level.prefix(while: \.isSidebarPinned).count
            guard item.isSidebarPinned ? slot <= pinnedCount : slot >= pinnedCount else { return nil }
            index = item.isSidebarPinned ? slot : slot - pinnedCount
        }
        return Position(parent: parent, siblings: group, index: index)
    }

    func canMove(_ item: Item, to destination: Destination) -> Bool {
        position(for: item, at: destination) != nil
    }

    @discardableResult
    func move(_ item: Item, to destination: Destination, context: ModelContext) throws -> Bool {
        guard let position = position(for: item, at: destination) else { return false }
        if item.parent?.id == position.parent?.id {
            let group = children(of: position.parent).filter { $0.isSidebarPinned == item.isSidebarPinned }
            if group.firstIndex(where: { $0.id == item.id }) == position.index { return true }
        }
        try commit(item, pinned: item.isSidebarPinned, at: position, context: context)
        return true
    }

    func togglePin(_ item: Item, context: ModelContext) throws {
        guard !item.isInTrash, item.kind == .area || item.kind == .project else { return }
        let parent = area(of: item)
        let others = children(of: parent).filter { $0.isSidebarPinned != item.isSidebarPinned }
        try commit(item, pinned: !item.isSidebarPinned,
                   at: Position(parent: item.parent, siblings: others, index: 0), context: context)
    }

    private func commit(_ item: Item, pinned: Bool, at position: Position, context: ModelContext) throws {
        let group = position.siblings
        let index = position.index
        let lower = index > 0 ? group[index - 1].sortIndex : nil
        let upper = index < group.count ? group[index].sortIndex : nil
        let rank: Double
        switch (lower, upper) {
        case let (a?, b?): rank = a / 2 + b / 2
        case let (a?, nil): rank = a + 1024
        case let (nil, b?): rank = b - 1024
        case (nil, nil): rank = 1024
        }
        let ranked: [(Item, Double)]
        if rank.isFinite && (lower.map { $0 < rank } ?? true) && (upper.map { rank < $0 } ?? true) {
            ranked = [(item, rank)]
        } else {
            // Equal legacy ranks or exhausted floating-point space need a single atomic reindex.
            var ordered = group
            ordered.insert(item, at: index)
            ranked = ordered.enumerated().map { ($0.element, Double($0.offset + 1) * 1024) }
        }
        let changed = ranked.filter { $0.0.id == item.id || $0.0.sortIndex != $0.1 }
        let oldRanks = changed.map { ($0.0, $0.0.sortIndex, $0.0.modifiedAt) }
        let oldParent = item.parent
        let oldPin = item.isSidebarPinned
        item.parent = position.parent
        item.isSidebarPinned = pinned
        for (node, value) in changed {
            node.sortIndex = value
            node.touch()
        }
        do { try context.save() }
        catch {
            item.parent = oldParent
            item.isSidebarPinned = oldPin
            for (node, rank, modified) in oldRanks {
                node.sortIndex = rank
                node.modifiedAt = modified
            }
            throw error
        }
    }
}
