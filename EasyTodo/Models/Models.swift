import Foundation
import SwiftData

enum ItemKind: Int, CaseIterable, Identifiable {
    case area = 0, project = 1, heading = 2, todo = 3, checklist = 4
    var id: Int { rawValue }
    var symbol: String {
        switch self {
        case .area: return "square.stack.3d.up"
        case .project: return "folder"
        case .heading: return "text.alignleft"
        case .todo: return "circle"
        case .checklist: return "checklist"
        }
    }
    var title: String {
        switch self {
        case .area: return "区域"
        case .project: return "项目"
        case .heading: return "标题"
        case .todo: return "待办"
        case .checklist: return "清单项"
        }
    }
    var canContainChildren: Bool { self != .checklist }
    var listDepthContribution: Int {
        switch self {
        case .area, .project: return 0
        case .heading, .todo, .checklist: return 1
        }
    }
}

enum ItemStatus: Int {
    case open = 0, completed = 1, canceled = 2
}

@Model
final class Item {
    var id: UUID = UUID()
    var title: String = ""
    var notes: String = ""
    var kindRaw: Int = ItemKind.todo.rawValue
    var statusRaw: Int = ItemStatus.open.rawValue
    var createdAt: Date = Date()
    var modifiedAt: Date = Date()
    var completedAt: Date?
    // Before manual archiving, a completed record was immediately part of the logbook.
    var completionArchived: Bool?
    var completionSource: String?
    var completionBatchID: UUID?
    var startDate: Date?
    var deadline: Date?
    var reminder: Date?
    var isSomeday: Bool = false
    /// 旗帜（对应 Things 的红旗）
    var isFlagged: Bool = false
    var isSidebarPinned: Bool = false
    /// 今晚（Today 的 This Evening 分区）
    var isEvening: Bool = false
    var sortIndex: Double = 0
    var isDeleted: Bool = false
    var deletedAt: Date?

    var parent: Item?
    @Relationship(deleteRule: .cascade, inverse: \Item.parent)
    var children: [Item] = []

    var tags: [Tag] = []

    init(title: String = "", kind: ItemKind = .todo, parent: Item? = nil) {
        self.id = UUID()
        self.title = title
        self.kindRaw = kind.rawValue
        self.parent = parent
        self.createdAt = Date()
        self.modifiedAt = Date()
    }

    var kind: ItemKind {
        get { ItemKind(rawValue: kindRaw) ?? .todo }
        set { kindRaw = newValue.rawValue }
    }
    var status: ItemStatus {
        get { ItemStatus(rawValue: statusRaw) ?? .open }
        set { statusRaw = newValue.rawValue }
    }
    // SwiftData can transiently expose its own isDeleted flag on saved model instances.
    var isInTrash: Bool { deletedAt != nil || isDeleted }
    var isCompleted: Bool { status == .completed }
    var isPendingArchive: Bool { !isInTrash && isCompleted && completionArchived == false }
    var isArchived: Bool {
        !isInTrash && (status == .canceled || (isCompleted && completionArchived != false))
    }
    var hasChildren: Bool { !liveChildren.isEmpty }
    var listDepth: Int { Self.depth(through: self) ?? 0 }

    /// nil identifies a cycle. An empty root path has depth zero.
    static func depth(through parent: Item?, excluding excludedID: UUID? = nil) -> Int? {
        var visited = Set<UUID>()
        if let excludedID { visited.insert(excludedID) }
        var depth = 0
        var node = parent
        while let current = node {
            guard visited.insert(current.id).inserted else { return nil }
            depth += current.kind.listDepthContribution
            node = current.parent
        }
        return depth
    }

    func editText(_ field: ReferenceWritableKeyPath<Item, String>, to value: String) {
        guard self[keyPath: field] != value else { return }
        self[keyPath: field] = value
        touch()
    }

    func touch() {
        // A change on this device supersedes the revision we just observed, including
        // revisions from a peer whose clock is ahead of ours.
        let previous = max(modifiedAt, deletedAt ?? modifiedAt)
        modifiedAt = max(Date(), Date(timeIntervalSinceReferenceDate: previous.timeIntervalSinceReferenceDate.nextUp))
    }
}

@Model
final class Tag {
    var id: UUID = UUID()
    var name: String = ""
    var colorHex: String = "#8E8E93"
    var sharesWhenUnused: Bool = false
    var createdAt: Date = Date()

    @Relationship(inverse: \Item.tags)
    var items: [Item] = []

    init(name: String = "", colorHex: String = "#8E8E93") {
        self.id = UUID()
        self.name = name
        self.colorHex = colorHex
        self.createdAt = Date()
    }
}


/// A permanent deletion retains only the identity and its sync revision.
@Model
final class PurgedItem {
    var id: UUID = UUID()
    var removedAt: Date = Date()

    init(id: UUID, removedAt: Date) {
        self.id = id
        self.removedAt = removedAt
    }
}
