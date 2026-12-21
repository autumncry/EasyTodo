import SwiftUI
import WidgetKit

private extension WidgetList {
    var appearance: (title: String, symbol: String, color: Color) {
        switch self {
        case .today: ("今天", "star.fill", .yellow)
        case .inbox: ("收件箱", "tray.fill", .cyan)
        case .flagged: ("已加旗帜", "flag.fill", .orange)
        }
    }
}

struct TodoListView: View {
    let entry: ListEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if entry.rows.isEmpty {
                Text(entry.count == nil ? "打开 EasyTodo 载入列表" : "没有未完成的待办")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .multilineTextAlignment(.center)
            } else {
                GeometryReader { geometry in
                    let capacity = max(1, Int(geometry.size.height / 22))
                    let visible = entry.rows.prefix(capacity)
                    let height = min(30, geometry.size.height / CGFloat(visible.count))
                    VStack(spacing: 0) {
                        ForEach(visible) { task in
                            Link(destination: WidgetDestination(list: entry.list, itemID: task.id).url) {
                                taskLabel(task)
                                    .frame(height: height)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .privacySensitive()
                }
            }
        }
    }

    private var header: some View {
        let style = entry.list.appearance
        return HStack(spacing: 6) {
            Image(systemName: style.symbol)
                .foregroundStyle(style.color)
                .widgetAccentable()
            Text(style.title).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 2)
            if let count = entry.count {
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("还有 \(count) 项")
            }
        }
        .font(.headline)
    }

    private func taskLabel(_ task: WidgetTask) -> some View {
        HStack(spacing: 7) {
            Image(systemName: task.isSubtask ? "circle" : "square")
                .font(.system(size: task.isSubtask ? 9 : 12, weight: .medium))
                .foregroundStyle(task.isSubtask ? Color.blue : Color.secondary)
                .frame(width: 12)
                .accessibilityHidden(true)
            Text(verbatim: task.title)
                .font(.body)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let deadline = task.deadline, deadline < Calendar.current.startOfDay(for: entry.date) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("已逾期")
            } else if task.isEvening && entry.list == .today {
                Image(systemName: "moon.fill").foregroundStyle(.indigo).accessibilityLabel("今晚")
            } else if task.isFlagged && entry.list != .flagged {
                Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("已加旗帜")
            }
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}
