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
        var section: String
        let frame: CGRect
        let instance: UUID
    }

    private var rows: [UUID: Row] = [:]
    @Published private(set) var insertion: Insertion?

    func register(_ item: Item, section: String, frame: CGRect, instance: UUID) {
        rows[item.id] = Row(item: item, section: section, frame: frame, instance: instance)
    }

    func updateSection(_ section: String, item: Item, instance: UUID) {
        guard rows[item.id]?.instance == instance else { return }
        rows[item.id]?.section = section
    }

    func remove(_ item: Item, instance: UUID) {
        guard rows[item.id]?.instance == instance else { return }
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

    var body: some View {
        GripTouch { point in
            session.indicate(item, section: section, at: point)
        } ended: { point in
            do { try session.finish(item, section: section, at: point, context: context) }
            catch { showTaskNotice("排序未保存：" + error.localizedDescription) }
        } cancelled: {
            session.cancel()
        }
            .frame(width: 25, height: 44)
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

/// The List's long-press menu and vertical pan must yield only for touches that
/// actually started on the grip. Tapping the adjacent checkbox stays independent.
private struct GripTouch: UIViewRepresentable {
    let changed: (CGPoint) -> Void
    let ended: (CGPoint) -> Void
    let cancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIImageView {
        let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let icon = UIImageView(image: UIImage(systemName: "line.3.horizontal", withConfiguration: config))
        icon.contentMode = .center
        icon.tintColor = .secondaryLabel
        icon.isUserInteractionEnabled = true
        let press = GripPress(target: context.coordinator, action: #selector(Coordinator.track(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.delegate = context.coordinator
        icon.addGestureRecognizer(press)
        return icon
    }

    func updateUIView(_ uiView: UIImageView, context: Context) { context.coordinator.owner = self }

    /// UIKit also installs a lift recognizer on collection views that provide a
    /// context menu. Restrict precedence to ancestors of this specific handle.
    private final class GripPress: UILongPressGestureRecognizer {
        func takesPrecedence(over other: UIGestureRecognizer) -> Bool {
            guard let grip = view, let ancestor = other.view, !(ancestor is UIWindow),
                  !(other is UIScreenEdgePanGestureRecognizer) else { return false }
            return grip.isDescendant(of: ancestor)
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
            takesPrecedence(over: other) || super.canPrevent(other)
        }

        override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
            !takesPrecedence(over: other) && super.canBePrevented(by: other)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: GripTouch
        init(_ owner: GripTouch) { self.owner = owner }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            (gesture as? GripPress)?.takesPrecedence(over: other) == true
        }

        @objc func track(_ press: UILongPressGestureRecognizer) {
            guard let view = press.view, let window = view.window else { owner.cancelled(); return }
            let point = press.location(in: window)
            switch press.state {
            case .began, .changed:
                view.tintColor = window.tintColor
                owner.changed(point)
            case .ended:
                view.tintColor = .secondaryLabel
                owner.ended(point)
            case .cancelled, .failed:
                view.tintColor = .secondaryLabel
                owner.cancelled()
            default: break
            }
        }
    }
}

struct IOSTaskRowDrop: ViewModifier {
    let item: Item
    @ObservedObject var session: IOSTaskReorderSession
    let section: String
    @State private var instance = UUID()

    func body(content: Content) -> some View {
        let marker = session.insertion
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                session.register(item, section: section, frame: frame, instance: instance)
            }
            .onChange(of: section) { _, next in session.updateSection(next, item: item, instance: instance) }
            .onDisappear { session.remove(item, instance: instance) }
            .overlay(alignment: marker?.after == true ? .bottom : .top) {
                if marker?.target == item.id {
                    Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
                }
            }
    }
}
#endif
