import SwiftUI
import SwiftData

struct ItemRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: Item
    let depth: Int
    let hasChildren: Bool
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void
    let reorderSession: TaskReorderSession
    let section: String
    var sourcePath: String?
    var onSelect: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {

            CompletionControl(item: item, reorderSession: reorderSession, section: section)

            Button { onSelect?() } label: {
                HStack(spacing: 8) {
                    if item.kind == .project || item.kind == .area {
                        Image(systemName: item.kind.symbol)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .modifier(TaskTitleFont(for: item))
                            .strikethrough(item.isCompleted)
                            .foregroundStyle(item.isCompleted ? .secondary : .primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        if let sourcePath, !sourcePath.isEmpty {
                            Text(sourcePath)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(sourcePath)
                        }
                    }

                    Spacer(minLength: 6)

                    if hasChildren && !item.isArchived && item.kind != .checklist {
                        Text("\(item.activeChildren.filter { $0.isOpen }.count)/\(item.activeChildren.count)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    ForEach(TaskTags.unique(item.tags.map(\.name)), id: \.self) { name in
                        Text(name)
                            .font(.system(size: 10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    if let label = RowFormatting.dateLabel(for: item) {
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if item.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("taskRow." + item.id.uuidString)
            #if os(macOS)
            .overlay {
                MacTaskTitleMouseArea(
                    activate: { onSelect?() },
                    doubleClick: { if hasChildren { onToggleCollapse() } else { onSelect?() } }
                )
                .accessibilityHidden(true)
            }
            .accessibilityActions {
                if hasChildren { Button(isCollapsed ? "展开子项" : "收起子项", action: onToggleCollapse) }
            }
            #endif
            #if os(iOS)
            if hasChildren {
                Button(action: onToggleCollapse) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: TaskRowMetrics.controlSize, height: TaskRowMetrics.controlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCollapsed ? "展开子项" : "收起子项")
            }
            #endif
        }
        .padding(.leading, TaskHierarchyAppearance.indent(for: depth))
        .padding(.vertical, 1)
    }
}

#if os(macOS)
/// Keep the click recognizers on the title and trailing row content only. The
/// completion control and reorder grip own their own mouse sequences.
private struct MacTaskTitleMouseArea: NSViewRepresentable {
    let activate: () -> Void
    let doubleClick: () -> Void

    func makeNSView(context: Context) -> MouseArea { MouseArea() }
    func updateNSView(_ view: MouseArea, context: Context) {
        view.activate = activate
        view.doubleClick = doubleClick
    }

    final class MouseArea: NSView, NSGestureRecognizerDelegate {
        var activate: (() -> Void)?
        var doubleClick: (() -> Void)?

        init() {
            super.init(frame: .zero)
            let single = NSClickGestureRecognizer(target: self, action: #selector(singleClick))
            let double = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked))
            double.numberOfClicksRequired = 2
            single.buttonMask = 1
            double.buttonMask = 1
            single.delegate = self
            addGestureRecognizer(single)
            addGestureRecognizer(double)
        }
        required init?(coder: NSCoder) { nil }

        func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                               shouldRequireFailureOf other: NSGestureRecognizer) -> Bool {
            other.view === self && (other as? NSClickGestureRecognizer)?.numberOfClicksRequired == 2
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { false }
        @objc private func singleClick() { activate?() }
        @objc private func doubleClicked() { doubleClick?() }
    }
}
#endif

private enum TaskRowMetrics {
    #if os(iOS)
    static let controlSize: CGFloat = 44
    #else
    static let controlSize: CGFloat = 30
    #endif
}

/// The same action is used by checkboxes, swipes, and context menus, including
/// checklist entries that are edited directly in the detail pane.
struct CompletionControl: View {
    enum Appearance { case checkbox, action }
    @Environment(\.modelContext) private var context
    @Environment(\.showTaskNotice) private var showTaskNotice
    @Environment(\.completionSource) private var completionSource
    let item: Item
    var appearance: Appearance = .checkbox
    var reorderSession: TaskReorderSession?
    var section = ""

    #if os(macOS)
    @State private var hoveringCompletion = false
    #endif

    private var title: String {
        switch item.status {
        case .open: return "标为完成"
        case .completed: return "取消完成"
        case .canceled: return "重新打开"
        }
    }

    private var accessibilityStatus: String {
        switch item.status {
        case .open: return "未完成"
        case .completed: return "已完成"
        case .canceled: return "已取消"
        }
    }

    var body: some View {
        switch appearance {
        case .checkbox:
            if let reorderSession, item.isVisibleInActiveLists {
                #if os(macOS)
                HStack(spacing: 0) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                        .opacity(TaskHierarchyAppearance.markerDepth(for: item) <= 1 || hoveringCompletion ? 1 : 0)
                    .accessibilityLabel("拖动调整同级顺序")
                        .accessibilityIdentifier("taskGrip." + item.id.uuidString)
                    checkbox
                }
                .overlay {
                    MacTaskReorderMouseArea(item: item, session: reorderSession, section: section, toggle: toggle)
                        .accessibilityHidden(true)
                }
                .onHover { hoveringCompletion = $0 }
                .help("点按标记更改完成状态，拖动可调整同级顺序")
                #else
                HStack(spacing: 0) {
                    IOSTaskReorderGrip(item: item, session: reorderSession.touch, section: section)
                    checkbox
                }
                #endif
            } else {
                checkbox
            }
        case .action:
            Button(action: toggle) { Label(title, systemImage: item.status == .open ? "checkmark.square" : "arrow.uturn.backward") }
        }
    }

    private var checkbox: some View {
        Button(action: toggle) {
            TaskHierarchyMarker(depth: TaskHierarchyAppearance.markerDepth(for: item), status: item.status, isFlagged: item.isFlagged)
            .frame(width: TaskRowMetrics.controlSize, height: TaskRowMetrics.controlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("taskCompletion." + item.id.uuidString)
        .accessibilityValue(accessibilityStatus)
    }

    private func toggle() {
        let previous = item.status
        let reopeningArchived = item.isArchived
        let hasChildren = item.children.contains { !$0.isInTrash }
        do {
            let count = try ItemActions.toggle(item, context: context, source: completionSource)
            if previous == .open && hasChildren {
                let message = count > 0
                    ? "已完成「\(item.title)」，本次一并完成 \(count) 个子项。"
                    : "已完成「\(item.title)」。"
                showTaskNotice(message)
            } else if previous == .canceled {
                showTaskNotice("已重新打开「\(item.title)」。")
            } else if reopeningArchived {
                showTaskNotice("已取消完成，可在原列表查看「\(item.title)」。")
            } else if previous == .completed && hasChildren {
                showTaskNotice("已取消「\(item.title)」的完成标记。")
            }
        } catch {
            showTaskNotice("无法更改完成状态：\(error.localizedDescription)")
        }
    }
}

enum RowFormatting {
    static func dateLabel(for item: Item) -> String? {
        if item.isSomeday || item.startDate != nil {
            return TaskSchedule(item).summary
        }
        if let deadline = item.deadline {
            return TaskSchedule.dateLabel(deadline) + " 截止"
        }
        return nil
    }
}
