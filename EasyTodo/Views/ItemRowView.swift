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
            if depth > 0 { Color.clear.frame(width: CGFloat(depth) * 18, height: 1) }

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
            } else {
                Color.clear.frame(width: TaskRowMetrics.controlSize, height: 1)
            }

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

                    ForEach(item.tags) { tag in
                        Text(tag.name)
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
        }
        .padding(.vertical, 1)
    }
}

// Use the stored task depth even when a filtered list displays a nested task at its top level.
private struct TaskLevelStyle {
    let checkbox: CGFloat
    let macTitle: CGFloat
    let phoneTitle: CGFloat
    let weight: Font.Weight

    private static let levels: [Self] = [
        .init(checkbox: 24, macTitle: 18, phoneTitle: 21, weight: .semibold),
        .init(checkbox: 20, macTitle: 16, phoneTitle: 19, weight: .medium),
        .init(checkbox: 17, macTitle: 14, phoneTitle: 17, weight: .regular),
        .init(checkbox: 15, macTitle: 13, phoneTitle: 16, weight: .regular),
        .init(checkbox: 13, macTitle: 12, phoneTitle: 15, weight: .regular)
    ]

    static func style(for item: Item) -> Self {
        levels[min(max(item.listDepth, 1), levels.count) - 1]
    }
}

struct TaskTitleFont: ViewModifier {
    @Environment(\.legibilityWeight) private var legibilityWeight
    @ScaledMetric private var pointSize: CGFloat
    private let weight: Font.Weight

    init(for item: Item) {
        let style = TaskLevelStyle.style(for: item)
        #if os(macOS)
        _pointSize = ScaledMetric(wrappedValue: style.macTitle, relativeTo: .body)
        #else
        _pointSize = ScaledMetric(wrappedValue: style.phoneTitle, relativeTo: .body)
        #endif
        weight = style.weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: pointSize, weight: legibilityWeight == .bold ? .bold : weight))
    }
}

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

    private var boxSize: CGFloat {
        TaskLevelStyle.style(for: item).checkbox
    }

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
                        .accessibilityLabel("拖动调整同级顺序")
                        .accessibilityIdentifier("taskGrip." + item.id.uuidString)
                    checkbox
                }
                .overlay {
                    MacTaskReorderMouseArea(item: item, session: reorderSession, section: section, toggle: toggle)
                        .accessibilityHidden(true)
                }
                .help("点击方框完成，拖动方框或抓手调整同级顺序")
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
            ZStack {
                RoundedRectangle(cornerRadius: boxSize * 0.21, style: .continuous)
                    .strokeBorder(item.isFlagged ? Color.orange : Color.secondary.opacity(0.8), lineWidth: 1.4)
                    .frame(width: boxSize, height: boxSize)
                if item.status != .open {
                    Image(systemName: item.isCompleted ? "checkmark" : "minus")
                        .font(.system(size: boxSize * 0.6, weight: .bold))
                        .foregroundStyle(.primary)
                }
            }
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
        if item.isSomeday { return "某天" }
        let cal = Calendar.current
        if let d = item.startDate {
            if cal.isDateInToday(d) { return item.isEvening ? "今晚" : "今天" }
            if cal.isDateInTomorrow(d) { return "明天" }
            return d.formatted(.dateTime.month().day())
        }
        if let d = item.deadline {
            if cal.isDateInToday(d) { return "今天" }
            if cal.isDateInTomorrow(d) { return "明天" }
            return d.formatted(.dateTime.month().day()) + " 截止"
        }
        return nil
    }
}
