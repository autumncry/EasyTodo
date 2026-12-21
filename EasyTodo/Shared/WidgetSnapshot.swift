import Foundation

enum WidgetList: String, CaseIterable, Codable, Sendable {
    case today, inbox, flagged
}

struct WidgetDestination: Equatable {
    let list: WidgetList
    let itemID: UUID?

    init(list: WidgetList, itemID: UUID? = nil) {
        self.list = list
        self.itemID = itemID
    }

    var url: URL {
        let base = URL(string: "easytodo://list/" + list.rawValue)!
        return itemID.map { base.appendingPathComponent($0.uuidString) } ?? base
    }

    init?(url: URL) {
        let parts = url.pathComponents
        guard url.scheme == "easytodo", url.host == "list",
              (2...3).contains(parts.count), let list = WidgetList(rawValue: parts[1]) else { return nil }
        if parts.count == 3 {
            guard let id = UUID(uuidString: parts[2]) else { return nil }
            self.init(list: list, itemID: id)
        } else {
            self.init(list: list)
        }
    }
}

/// Keep dates in the snapshot so the widget can change days while EasyTodo is closed.
struct WidgetTask: Identifiable, Codable, Equatable {
    let id: UUID
    let title: String
    let startDate: Date?
    let deadline: Date?
    let isEvening: Bool
    let isFlagged: Bool
    let isRoot: Bool
    let isSubtask: Bool
}

enum TaskDay {
    static func isDue(start: Date?, deadline: Date?, on date: Date, calendar: Calendar) -> Bool {
        if let start, calendar.compare(start, to: date, toGranularity: .day) != .orderedDescending { return true }
        if let deadline, calendar.compare(deadline, to: date, toGranularity: .day) != .orderedDescending { return true }
        return false
    }
}

struct WidgetSnapshot: Codable, Equatable {
    static let kind = "EasyTodoList"
    let records: [WidgetTask]

    func tasks(for list: WidgetList, at date: Date, calendar: Calendar = .current) -> [WidgetTask] {
        if list == .flagged { return records.filter(\.isFlagged) }
        let matches = records.filter { task in
            let today = TaskDay.isDue(start: task.startDate, deadline: task.deadline, on: date, calendar: calendar)
            return list == .today ? today : task.isRoot && !today
        }
        guard list == .today else { return matches }
        return matches.filter { !$0.isEvening } + matches.filter(\.isEvening)
    }

    static var fileURL: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "EasyTodoWidgetGroup") as? String,
              !group.isEmpty, !group.hasPrefix(".") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("TodoList-v1.json")
    }
}
