import AppIntents
import SwiftUI
import WidgetKit

extension WidgetList: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "待办列表"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .today: "今天", .inbox: "收件箱", .flagged: "已加旗帜"
    ]
}

struct ListConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择待办列表"

    @Parameter(title: "列表", default: .today)
    var list: WidgetList
}

struct ListEntry: TimelineEntry {
    let date: Date
    let list: WidgetList
    let count: Int?
    let rows: [WidgetTask]

    init(date: Date, list: WidgetList, snapshot: WidgetSnapshot?) {
        self.date = date
        self.list = list
        let tasks = snapshot?.tasks(for: list, at: date)
        count = tasks?.count
        rows = Array((tasks ?? []).prefix(12))
    }

    static func sample(_ list: WidgetList) -> Self {
        let now = Date()
        let titles = ["整理本周计划", "确认出发时间", "取快递", "给花浇水"]
        let samples = titles.enumerated().map { index, title in
            WidgetTask(id: UUID(), title: title, startDate: list == .today ? now : nil,
                       deadline: nil, isEvening: index == 3 && list == .today,
                       isFlagged: list == .flagged || index == 1, isRoot: true, isSubtask: false)
        }
        return ListEntry(date: now, list: list, snapshot: WidgetSnapshot(records: samples))
    }
}

struct ListProvider: AppIntentTimelineProvider {
    private func read() -> WidgetSnapshot? {
        guard let url = WidgetSnapshot.fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    func placeholder(in context: Context) -> ListEntry { .sample(.today) }

    func snapshot(for configuration: ListConfiguration, in context: Context) async -> ListEntry {
        if context.isPreview { return .sample(configuration.list) }
        return ListEntry(date: .now, list: configuration.list, snapshot: read())
    }

    func timeline(for configuration: ListConfiguration, in context: Context) async -> Timeline<ListEntry> {
        let now = Date()
        let snapshot = read()
        var entries = [ListEntry(date: now, list: configuration.list, snapshot: snapshot)]
        if let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end {
            entries.append(ListEntry(date: midnight, list: configuration.list, snapshot: snapshot))
        }
        let refresh = snapshot == nil ? now.addingTimeInterval(900) : entries.last!.date
        return Timeline(entries: entries, policy: .after(refresh))
    }
}

@main
struct EasyTodoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetSnapshot.kind, intent: ListConfiguration.self,
                               provider: ListProvider()) { entry in
            TodoListView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(WidgetDestination(list: entry.list).url)
        }
        .configurationDisplayName("待办列表")
        .description("查看今天、收件箱或已加旗帜的未完成待办。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
