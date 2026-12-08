import Foundation
import SwiftData

enum ItemOrdering {
    /// SwiftData relationships and independently-synced ranks have no implicit tie order.
    static func precedes(_ lhs: Item, _ rhs: Item) -> Bool {
        if lhs.sortIndex.isNaN != rhs.sortIndex.isNaN { return !lhs.sortIndex.isNaN }
        if lhs.sortIndex < rhs.sortIndex { return true }
        if rhs.sortIndex < lhs.sortIndex { return false }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func siblings(of item: Item, context: ModelContext) throws -> [Item] {
        if let parent = item.parent { return parent.activeChildren }
        let roots = FetchDescriptor<Item>(predicate: #Predicate { $0.parent == nil })
        return try context.fetch(roots).filter(\.isVisibleInActiveLists).sorted(by: precedes)
    }

    @discardableResult
    static func move(_ item: Item, up: Bool, context: ModelContext) throws -> Bool {
        guard item.isVisibleInActiveLists, item.modelContext === context else { return false }
        let siblings = try siblings(of: item, context: context)
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else { return false }
        let otherIndex = up ? index - 1 : index + 1
        guard siblings.indices.contains(otherIndex) else { return false }
        return try place(item, relativeTo: siblings[otherIndex], after: !up, among: siblings, context: context)
    }

    fileprivate static func place(_ source: Item, relativeTo target: Item, after: Bool,
                                  context: ModelContext) throws -> Bool {
        guard ItemActions.canReorder(source, relativeTo: target), source.modelContext === context,
              target.modelContext === context else { return false }
        let siblings = try siblings(of: source, context: context)
        return try place(source, relativeTo: target, after: after, among: siblings, context: context)
    }

    private static func place(_ source: Item, relativeTo target: Item, after: Bool, among siblings: [Item],
                              context: ModelContext) throws -> Bool {
        var ordered = siblings
        guard let oldIndex = ordered.firstIndex(where: { $0.id == source.id }) else { return false }
        ordered.remove(at: oldIndex)
        guard let targetIndex = ordered.firstIndex(where: { $0.id == target.id }) else { return false }
        let index = after ? targetIndex + 1 : targetIndex
        if index == oldIndex { return true }

        let lower = index > 0 ? ordered[index - 1].sortIndex : nil
        let upper = index < ordered.count ? ordered[index].sortIndex : nil
        let rank: Double
        switch (lower, upper) {
        case let (a?, b?): rank = a / 2 + b / 2
        case let (a?, nil): rank = a + 1024
        case let (nil, b?): rank = b - 1024
        case (nil, nil): return false
        }

        let changes: [(Item, Double)]
        if rank.isFinite && (lower.map { $0 < rank } ?? true) && (upper.map { rank < $0 } ?? true) {
            changes = [(source, rank)]
        } else {
            // Legacy ties or adjacent floating-point values leave no room for insertion.
            ordered.insert(source, at: index)
            changes = ordered.enumerated().compactMap { offset, item in
                let newRank = Double(offset + 1) * 1024
                return newRank == item.sortIndex && item.id != source.id ? nil : (item, newRank)
            }
        }
        let previous = changes.map { (item: $0.0, index: $0.0.sortIndex, revision: $0.0.modifiedAt) }
        for (item, newRank) in changes {
            item.sortIndex = newRank
            item.touch()
        }
        do { try context.save() }
        catch {
            for old in previous {
                old.item.sortIndex = old.index
                old.item.modifiedAt = old.revision
            }
            throw error
        }
        return true
    }
}

extension ItemActions {
    static func canReorder(_ source: Item, relativeTo target: Item) -> Bool {
        source.id != target.id && source.isVisibleInActiveLists && target.isVisibleInActiveLists &&
            source.parent?.id == target.parent?.id
    }

    @discardableResult
    static func reorder(_ source: Item, relativeTo target: Item, after: Bool,
                        context: ModelContext) throws -> Bool {
        try ItemOrdering.place(source, relativeTo: target, after: after, context: context)
    }
}
