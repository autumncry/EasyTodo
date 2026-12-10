import SwiftUI

enum SmartList: String, CaseIterable, Identifiable {
    case inbox, today, upcoming, anytime, someday, logbook, flagged

    var id: String { rawValue }
    var title: String {
        switch self {
        case .inbox: return "收件箱"
        case .today: return "今天"
        case .upcoming: return "计划"
        case .anytime: return "随时"
        case .someday: return "某天"
        case .logbook: return "已完成"
        case .flagged: return "已加旗帜"
        }
    }
    var symbol: String {
        switch self {
        case .inbox: return "tray.fill"
        case .today: return "star.fill"
        case .upcoming: return "calendar"
        case .anytime: return "square.3.layers.3d"
        case .someday: return "archivebox.fill"
        case .logbook: return "checkmark.rectangle.stack.fill"
        case .flagged: return "flag.fill"
        }
    }
    var tintColor: Color {
        switch self {
        case .inbox: return .cyan
        case .today: return .yellow
        case .upcoming: return .pink
        case .anytime: return .teal
        case .someday: return .orange
        case .logbook: return .green
        case .flagged: return .orange
        }
    }

    /// 侧栏主要分组里展示的（不含回收站）
    static var sidebarCases: [SmartList] { [.inbox, .today, .upcoming, .anytime, .someday, .logbook] }
}

enum NavTarget: Hashable {
    case smart(SmartList)
    case tag(String)
    case node(UUID)
    case trash

    var title: String {
        switch self {
        case .smart(let s): return s.title
        case .tag(let t): return "#" + t
        case .node: return "列表"
        case .trash: return "回收站"
        }
    }
}

struct FlatRow: Identifiable {
    let id: UUID
    let item: Item
    let depth: Int
    let hasChildren: Bool
    var sourcePath: String? = nil
}

struct RowSection: Identifiable {
    let id: String
    let title: String?
    let rows: [FlatRow]
}

extension Item {
    var liveChildren: [Item] {
        children.filter { !$0.isInTrash }.sorted(by: ItemOrdering.precedes)
    }
    var isOpen: Bool { !isInTrash && status == .open }
    var isVisibleInActiveLists: Bool { isOpen || isPendingArchive }
    var activeChildren: [Item] { liveChildren.filter(\.isVisibleInActiveLists) }

    /// The model retains the actual tree even when only one descendant is archived.
    var archiveSourcePath: String {
        var names: [String] = []
        var visited: Set<UUID> = [id]
        var ancestor = parent
        while let node = ancestor, visited.insert(node.id).inserted {
            if !node.title.isEmpty { names.append(node.title) }
            ancestor = node.parent
        }
        names.reverse()
        if let source = completionSource?.trimmingCharacters(in: .whitespacesAndNewlines),
           !source.isEmpty, !names.contains(source) {
            names.insert(source, at: 0)
        }
        return names.isEmpty ? SmartList.inbox.title : names.joined(separator: " › ")
    }

    var isToday: Bool {
        guard isVisibleInActiveLists else { return false }
        let cal = Calendar.current
        if let d = deadline, cal.isDateInToday(d) || d < Date() { return true }
        if let s = startDate, cal.isDateInToday(s) || s < Date() { return true }
        return false
    }
    var isUpcoming: Bool {
        guard isVisibleInActiveLists, !isSomeday, !isEvening else { return false }
        let cal = Calendar.current
        guard let startDate else { return false }
        return cal.compare(startDate, to: Date(), toGranularity: .day) == .orderedDescending
    }
    var isAnytime: Bool {
        guard isVisibleInActiveLists, !isSomeday, !isEvening, !isToday else { return false }
        return startDate == nil && deadline == nil
    }
    var isLogbook: Bool { isArchived }

    func flattenRows(collapsed: Set<UUID>, depth: Int = 0, into out: inout [FlatRow]) {
        guard isVisibleInActiveLists else { return }
        let kids = activeChildren
        out.append(FlatRow(id: id, item: self, depth: depth, hasChildren: !kids.isEmpty))
        guard !collapsed.contains(id) else { return }
        for child in kids { child.flattenRows(collapsed: collapsed, depth: depth + 1, into: &out) }
    }
}

enum SmartListQuery {
    static func items(for list: SmartList, in all: [Item]) -> [Item] {
        let live = all.filter { $0.kind != .heading }
        switch list {
        case .inbox:
            return live.filter { $0.isVisibleInActiveLists && $0.parent == nil && !$0.isToday }
        case .today:
            return live.filter { $0.isToday && !$0.isEvening }
        case .upcoming:
            return live.filter { $0.isUpcoming }
        case .anytime:
            return live.filter { $0.isAnytime }
        case .someday:
            return live.filter { $0.isVisibleInActiveLists && $0.isSomeday }
        case .logbook:
            return all.filter { $0.isLogbook }
                .sorted { ($0.completedAt ?? $0.modifiedAt) > ($1.completedAt ?? $1.modifiedAt) }
        case .flagged:
            return live.filter { $0.isVisibleInActiveLists && $0.isFlagged }
        }
    }

    static func badgeCount(for list: SmartList, in all: [Item]) -> Int {
        if list == .logbook {
            return all.count { $0.isArchived && $0.status == .completed }
        }
        if list == .today {
            return all.count { $0.kind != .heading && $0.isOpen && $0.isToday }
        }
        return items(for: list, in: all).count(where: \.isOpen)
    }

    static func completedSections(in all: [Item], collapsed: Set<UUID> = [],
                                  query: String = "") -> [RowSection] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let records = all.filter {
            $0.isLogbook && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term))
        }
        func section(status: ItemStatus, id: String, title: String?) -> RowSection? {
            let members = records.filter { $0.status == status }
            guard !members.isEmpty else { return nil }
            let memberIDs = Set(members.map(\.id))
            let children = Dictionary(grouping: members, by: { $0.parent?.id })
            let roots = members.filter { item in
                guard let parentID = item.parent?.id else { return true }
                return !memberIDs.contains(parentID)
            }.sorted {
                let left = $0.completedAt ?? $0.modifiedAt
                let right = $1.completedAt ?? $1.modifiedAt
                return left == right ? $0.id.uuidString < $1.id.uuidString : left > right
            }
            var rows: [FlatRow] = []
            var visited = Set<UUID>()
            func append(_ item: Item, depth: Int) {
                guard visited.insert(item.id).inserted else { return }
                let descendants = children[item.id] ?? []
                rows.append(FlatRow(id: item.id, item: item, depth: depth, hasChildren: !descendants.isEmpty,
                                    sourcePath: item.archiveSourcePath))
                guard !collapsed.contains(item.id) else { return }
                for child in descendants.sorted(by: ItemOrdering.precedes) { append(child, depth: depth + 1) }
            }
            for root in roots { append(root, depth: 0) }
            return RowSection(id: id, title: title, rows: rows)
        }
        return [section(status: .completed, id: "completed", title: nil),
                section(status: .canceled, id: "canceled", title: "已取消")].compactMap { $0 }
    }

    /// 今天：主区 + 今晚（This Evening）两个分区
    static func todaySections(in all: [Item]) -> [RowSection] {
        let today = items(for: .today, in: all)
        let evening = all.filter { $0.kind != .heading && $0.isVisibleInActiveLists && $0.isEvening && $0.isToday }
        var sections: [RowSection] = []
        if !today.isEmpty {
            sections.append(RowSection(id: "today", title: nil,
                rows: today.sorted(by: ItemOrdering.precedes)
                    .map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: !$0.activeChildren.isEmpty) }))
        }
        if !evening.isEmpty {
            sections.append(RowSection(id: "evening", title: "今晚",
                rows: evening.sorted(by: ItemOrdering.precedes)
                    .map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: !$0.activeChildren.isEmpty) }))
        }
        return sections
    }
}
