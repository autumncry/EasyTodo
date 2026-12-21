#if os(macOS)
import Foundation
import SwiftData
import WidgetKit

extension WidgetSnapshot {
    init(items: [Item]) {
        let candidates = items.filter { item in
            item.isOpen && (item.kind == .todo || item.kind == .checklist) &&
                (item.parent == nil || item.isFlagged || item.startDate != nil || item.deadline != nil)
        }
        records = candidates.sorted(by: ItemOrdering.precedes).map { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return WidgetTask(id: item.id, title: title.isEmpty ? "未命名待办" : String(title.prefix(160)),
                              startDate: item.startDate, deadline: item.deadline,
                              isEvening: item.isEvening, isFlagged: item.isFlagged,
                              isRoot: item.parent == nil, isSubtask: item.kind == .checklist || item.listDepth > 1)
        }
    }

    /// Read committed data in a fresh context, including changes made by the LAN merger.
    @MainActor static func publish(from container: ModelContainer) {
        guard let url = fileURL else { return }
        do {
            let reader = ModelContext(container)
            let snapshot = WidgetSnapshot(items: try reader.fetch(FetchDescriptor<Item>()))
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(snapshot)
            guard data != (try? Data(contentsOf: url)) else { return }
            try data.write(to: url, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        } catch {
            NSLog("EasyTodo: 无法更新桌面小组件 %@", error.localizedDescription)
        }
    }
}
#endif
