import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Shared by the rows of one list, so a drag cannot accidentally reorder another
/// window, another checklist, or another section (for example Today → This Evening).
@MainActor
final class TaskReorderSession: ObservableObject {
    static let type = UTType(exportedAs: "com.caorunyu.easytodo.task-order")
    private var drag: (item: Item, section: String, token: UUID)?

    #if os(iOS)
    let touch = IOSTaskReorderSession()
    #endif

    func begin(_ item: Item, section: String) -> Data {
        let token = UUID()
        drag = (item, section, token)
        return Data(token.uuidString.utf8)
    }

    func accepts(_ target: Item, section: String) -> Bool {
        guard let drag, drag.section == section else { return false }
        return ItemActions.canReorder(drag.item, relativeTo: target)
    }

    func finish(_ info: DropInfo, target: Item, section: String, after: Bool,
                context: ModelContext, reportError: @escaping @MainActor (String) -> Void) -> Bool {
        guard accepts(target, section: section), let active = drag,
              let provider = info.itemProviders(for: [Self.type]).first else { return false }
        drag = nil
        let sourceID = active.item.id
        let targetID = target.id
        let token = active.token
        let applyMove: @MainActor @Sendable () -> Void = {
            do {
                let query = FetchDescriptor<Item>(predicate: #Predicate { $0.id == sourceID || $0.id == targetID })
                let pair = try context.fetch(query)
                guard let source = pair.first(where: { $0.id == sourceID }),
                      let anchor = pair.first(where: { $0.id == targetID }) else { return }
                _ = try ItemActions.reorder(source, relativeTo: anchor, after: after, context: context)
            } catch {
                reportError("排序未保存：" + error.localizedDescription)
            }
        }
        // A cancelled drag may have left a cached source. Accept only this
        // drag's actual payload, then recheck the current persisted hierarchy on the main actor.
        provider.loadDataRepresentation(forTypeIdentifier: Self.type.identifier) { data, _ in
            guard let data, String(decoding: data, as: UTF8.self) == token.uuidString else { return }
            Task { await applyMove() }
        }
        return true
    }
}

struct TaskRowDrop: ViewModifier {
    @Environment(\.modelContext) private var context
    @Environment(\.showTaskNotice) private var showTaskNotice
    let item: Item
    let session: TaskReorderSession
    let section: String
    @State private var after: Bool?
    @State private var height: CGFloat = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if item.isVisibleInActiveLists {
            #if os(iOS)
            content.modifier(IOSTaskRowDrop(item: item, session: session.touch, section: section))
            #else
            content
                .contentShape(Rectangle())
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .overlay(alignment: after == true ? .bottom : .top) {
                    if after != nil {
                        Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
                    }
                }
                .onDrop(of: [TaskReorderSession.type], delegate: RowDropDelegate(
                    accepts: { session.accepts(item, section: section) },
                    midpoint: height / 2,
                    indicate: { after = $0 },
                    commit: { info, after in
                        session.finish(info, target: item, section: section, after: after,
                                       context: context, reportError: { showTaskNotice($0) })
                    }))
            #endif
        } else {
            content
        }
    }
}

private struct RowDropDelegate: DropDelegate {
    let accepts: () -> Bool
    let midpoint: CGFloat
    let indicate: (Bool?) -> Void
    let commit: (DropInfo, Bool) -> Bool

    func validateDrop(info: DropInfo) -> Bool { accepts() }

    func dropEntered(info: DropInfo) {
        if accepts() { indicate(info.location.y >= midpoint) }
    }
    func dropExited(info: DropInfo) { indicate(nil) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let allowed = accepts()
        indicate(allowed ? info.location.y >= midpoint : nil)
        return DropProposal(operation: allowed ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        indicate(nil)
        return commit(info, info.location.y >= midpoint)
    }
}


#if os(macOS)
/// AppKit distinguishes click and drag before invoking either action. A SwiftUI
/// Button inside an onDrag source can otherwise complete a task on mouse-up after a move.
struct MacTaskReorderMouseArea: NSViewRepresentable {
    let item: Item
    let session: TaskReorderSession
    let section: String
    let toggle: () -> Void

    func makeNSView(context: Context) -> MouseArea { MouseArea() }

    func updateNSView(_ view: MouseArea, context: Context) {
        view.label = item.title
        view.payload = { session.begin(item, section: section) }
        view.toggle = toggle
    }

    final class MouseArea: NSView, NSDraggingSource {
        var label = ""
        var payload: (() -> Data)?
        var toggle: (() -> Void)?
        private var pressedAt: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { false }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(NSRect(x: 0, y: 0, width: 14, height: bounds.height), cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            pressedAt = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pressedAt else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) >= 4, let data = payload?() else { return }
            pressedAt = nil
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setData(data, forType: .init(TaskReorderSession.type.identifier))
            let dragging = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: NSColor.labelColor
            ])
            let size = NSSize(width: min(max(text.size().width + 20, 40), 260), height: 28)
            let preview = NSImage(size: size, flipped: false) { rect in
                NSColor.controlBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                text.draw(in: rect.insetBy(dx: 10, dy: 5))
                return true
            }
            dragging.setDraggingFrame(NSRect(origin: NSPoint(x: point.x, y: point.y - size.height / 2),
                                              size: size), contents: preview)
            beginDraggingSession(with: [dragging], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = pressedAt else { return }
            pressedAt = nil
            let end = convert(event.locationInWindow, from: nil)
            if start.x >= 14 && end.x >= 14 && bounds.contains(end) { toggle?() }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }
    }
}
#endif
