#if os(iOS)
import SwiftUI
import SwiftData

/// iOS List owns the collection view's native drop delegate. Resolve a gesture on
/// the dedicated grip against row frames in the same window instead.
@MainActor
final class IOSTaskReorderSession: ObservableObject {
    struct Insertion: Equatable {
        let target: UUID
        let after: Bool
    }

    private struct Row {
        let item: Item
        let section: String
        let frame: CGRect
    }

    private var rows: [UUID: Row] = [:]
    @Published private(set) var insertion: Insertion?

    func register(_ item: Item, section: String, frame: CGRect) {
        rows[item.id] = Row(item: item, section: section, frame: frame)
    }

    func remove(_ item: Item) {
        rows.removeValue(forKey: item.id)
        if insertion?.target == item.id { insertion = nil }
    }

    private func destination(for source: Item, section: String, at point: CGPoint) -> Insertion? {
        // List places padding between rows. The nearer row owns the shared gap.
        let hit = rows.values.filter { $0.frame.insetBy(dx: -8, dy: -10).contains(point) }
            .min { abs($0.frame.midY - point.y) < abs($1.frame.midY - point.y) }
        guard let hit, hit.section == section, ItemActions.canReorder(source, relativeTo: hit.item)
        else { return nil }
        return Insertion(target: hit.item.id, after: point.y >= hit.frame.midY)
    }

    func indicate(_ item: Item, section: String, at point: CGPoint) {
        let location = destination(for: item, section: section, at: point)
        if insertion != location { insertion = location }
    }

    func finish(_ item: Item, section: String, at point: CGPoint, context: ModelContext) throws {
        defer { insertion = nil }
        guard let location = destination(for: item, section: section, at: point),
              let target = rows[location.target]?.item else { return }
        try ItemActions.reorder(item, relativeTo: target, after: location.after, context: context)
    }

    func cancel() { insertion = nil }
}

struct IOSTaskReorderGrip: View {
    let item: Item
    let session: IOSTaskReorderSession
    let section: String
    @Environment(\.modelContext) private var context
    @Environment(\.showTaskNotice) private var showTaskNotice
    @GestureState private var dragging = false

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(dragging ? Color.accentColor : .secondary)
            .frame(width: 25, height: 44)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .global)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        session.indicate(item, section: section, at: value.location)
                    }
                    .onEnded { value in
                        do { try session.finish(item, section: section, at: value.location, context: context) }
                        catch { showTaskNotice("排序未保存：" + error.localizedDescription) }
                    }
            )
            .onChange(of: dragging) { _, active in if !active { session.cancel() } }
            .accessibilityLabel("调整同级顺序")
            .accessibilityIdentifier("taskGrip." + item.id.uuidString)
            .accessibilityAdjustableAction { direction in
                do {
                    switch direction {
                    case .decrement: try ItemOrdering.move(item, up: true, context: context)
                    case .increment: try ItemOrdering.move(item, up: false, context: context)
                    @unknown default: break
                    }
                } catch { showTaskNotice("排序未保存：" + error.localizedDescription) }
            }
    }
}

struct IOSTaskRowDrop: ViewModifier {
    let item: Item
    @ObservedObject var session: IOSTaskReorderSession
    let section: String

    func body(content: Content) -> some View {
        let marker = session.insertion
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                session.register(item, section: section, frame: frame)
            }
            .onDisappear { session.remove(item) }
            .overlay(alignment: marker?.after == true ? .bottom : .top) {
                if marker?.target == item.id {
                    Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
                }
            }
    }
}
#endif
