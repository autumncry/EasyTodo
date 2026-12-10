import Foundation
import SwiftData

@main
struct TagChecks {
    struct Failure: Error { var message: String }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    @MainActor
    static func main() throws {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        func store() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        }
        let a = try store(), b = try store(), freshPeer = try store()
        let origin = a.mainContext, peer = b.mainContext
        let task = Item(title: "Tag check")
        origin.insert(task)
        try origin.save()
        try check(TaskTags.choices([]) == ["日常", "家庭", "办公", "重要", "待定"], "Preset order")
        try TaskTags.toggle(" 压力测试 ", on: task, context: origin)
        try TaskTags.toggle("日常", on: task, context: origin)
        try TaskTags.toggle("Code", on: task, context: origin)
        let next = Item(title: "Second task")
        origin.insert(next)
        try TaskTags.toggle(" code ", on: next, context: origin)
        try check(try origin.fetchCount(FetchDescriptor<Tag>()) == 3, "Duplicate tag records")
        let outgoing = try SnapshotCodec.make(context: origin)
        _ = SnapshotMerger.apply(outgoing, context: peer)
        let received = try peer.fetch(FetchDescriptor<Item>()).first { $0.id == task.id }!
        try check(Set(received.tags.map(\.name)) == ["压力测试", "日常", "Code"], "Assigned tags failed to sync")
        try check(SnapshotMerger.apply(outgoing, context: peer) == 0, "Unchanged snapshot is not idempotent")
        try TaskTags.toggle("压力测试", on: received, context: peer)
        let removed = try SnapshotCodec.make(context: peer)
        _ = SnapshotMerger.apply(removed, context: origin)
        try check(!task.tags.contains { $0.name == "压力测试" }, "Detached tag still assigned on origin")
        let fresh = freshPeer.mainContext
        _ = SnapshotMerger.apply(removed, context: fresh)
        try check(try fresh.fetch(FetchDescriptor<Tag>()).contains { $0.name == "压力测试" }, "Reusable tag missing on new device")
        try check(SnapshotMerger.apply(removed, context: fresh) == 0, "Repeated detached catalog changed the store")
        try TaskTags.toggle("Code", on: task, context: origin)
        try check(task.tags.map(\.name) == ["日常"], "Other selected tag was changed")
        try check(TaskTags.choices(["Old", " old ", "新建", "日常"]).filter { TaskTags.key($0) == "old" }.count == 1, "Picker shows duplicate old labels")
        print("PASS tag presets, normalized identity, multi-select, transfer, removal, reusable custom catalog, replay")
    }
}
