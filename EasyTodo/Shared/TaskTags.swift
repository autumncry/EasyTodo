import Foundation
import SwiftData

/// Names are the existing wire identity. Keep display spelling while comparing
/// case-insensitively, so a typed name resolves to the same local tag as a picked one.
struct TaskTags {
    static let presets = ["日常", "家庭", "办公", "重要", "待定"]

    static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    static func key(_ name: String) -> String {
        clean(name).lowercased(with: Locale(identifier: "en_US_POSIX"))
    }

    static func unique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.map(clean).filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    static func choices(_ names: [String]) -> [String] {
        unique(presets + names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    private var byKey: [String: Tag] = [:]
    private(set) var inserted: [Tag] = []

    init(context: ModelContext) throws {
        let tags = try context.fetch(FetchDescriptor<Tag>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.id)]))
        for tag in tags where byKey[Self.key(tag.name)] == nil { byKey[Self.key(tag.name)] = tag }
    }

    mutating func resolve(_ names: [String], context: ModelContext) -> [Tag] {
        Self.unique(names).map { name in
            let key = Self.key(name)
            if let existing = byKey[key] { return existing }
            let tag = Tag(name: name)
            context.insert(tag)
            byKey[key] = tag
            inserted.append(tag)
            return tag
        }
    }

    static func toggle(_ name: String, on item: Item, context: ModelContext) throws {
        let cleaned = clean(name)
        guard !cleaned.isEmpty, !item.isInTrash else { return }
        if context.hasChanges { try context.save() }
        do {
            var catalog = try TaskTags(context: context)
            let canonical = key(cleaned)
            if item.tags.contains(where: { key($0.name) == canonical }) {
                // A deliberately detached label remains available to this user's other
                // devices. Unused labels left behind by a permanent purge stay private.
                for tag in catalog.resolve([cleaned], context: context) { tag.sharesWhenUnused = true }
                item.tags.removeAll { key($0.name) == canonical }
            } else {
                item.tags.append(contentsOf: catalog.resolve([cleaned], context: context))
            }
            item.touch()
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
