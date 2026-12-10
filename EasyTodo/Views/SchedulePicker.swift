import SwiftUI

enum SchedulePickerMode { case schedule, deadline }

/// A persistent anchor is needed for a popover. Row menu/swipe actions present the
/// same panel from ItemListPane after their transient menu has been dismissed.
struct SchedulePickerButton<Label: View>: View {
    let schedule: TaskSchedule
    var mode: SchedulePickerMode = .schedule
    let onEdit: (ScheduleEdit) throws -> Void
    @ViewBuilder let label: () -> Label
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { label() }
            .popover(isPresented: $showing) {
                SchedulePickerPanel(schedule: schedule, mode: mode, onEdit: onEdit) { showing = false }
            }
    }
}

struct SchedulePickerPanel: View {
    @Environment(\.calendar) private var userCalendar
    @Environment(\.timeZone) private var timeZone
    @State private var working: TaskSchedule
    @State private var displayedDay: Date
    @State private var errorMessage: String?
    let mode: SchedulePickerMode
    let onEdit: (ScheduleEdit) throws -> Void
    let close: () -> Void

    init(schedule: TaskSchedule, mode: SchedulePickerMode = .schedule,
         onEdit: @escaping (ScheduleEdit) throws -> Void, close: @escaping () -> Void) {
        self.mode = mode
        self.onEdit = onEdit
        self.close = close
        _working = State(initialValue: schedule)
        let anchor = mode == .deadline ? schedule.deadline : schedule.day.day(now: .now, calendar: .current)
        _displayedDay = State(initialValue: anchor ?? .now)
    }

    private var calendar: Calendar {
        var value = userCalendar
        value.timeZone = timeZone
        return value
    }
    private var month: ScheduleMonth { ScheduleMonth(containing: displayedDay, calendar: calendar) }
    private var chosenDay: Date? {
        mode == .deadline ? working.deadline : working.day.day(now: .now, calendar: calendar)
    }
    private var monthTitle: String {
        let parts = calendar.dateComponents([.year, .month], from: month.start)
        return "\(parts.year ?? 0)年\(parts.month ?? 0)月"
    }

    var body: some View {
        #if os(macOS)
        fields.frame(width: 250).padding(12)
        #else
        ScrollView {
            fields.frame(maxWidth: 390).padding(.horizontal, 16).padding(.vertical, 22)
                .frame(maxWidth: .infinity)
        }
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([.height(620), .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 7) {
            if mode == .schedule {
                shortcut("今天", icon: "star.fill", color: .yellow, day: .today)
                shortcut("今晚", icon: "moon.fill", color: .indigo, day: .evening)
                Divider()
            } else {
                Label("截止日期", systemImage: "flag").font(.headline)
                Divider()
            }
            HStack {
                monthButton(-1)
                Spacer()
                Menu {
                    Button("上一年") { displayedDay = month.offset(-12).start }
                    Button("回到本月") { displayedDay = .now }
                    Button("下一年") { displayedDay = month.offset(12).start }
                } label: { Text(monthTitle).font(.subheadline.weight(.semibold)) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer()
                monthButton(1)
            }
            let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(month.weekdays, id: \.self) { weekday in
                    Text(weekday).font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(Array(month.days.enumerated()), id: \.offset) { _, date in
                    if let date { dayButton(date) }
                    else { Color.clear.frame(height: dayHeight).accessibilityHidden(true) }
                }
            }
            Divider()
            if mode == .schedule {
                shortcut("某天", icon: "archivebox", color: .secondary, day: .someday)
                reminderRow
            }
            HStack {
                Button(mode == .deadline ? "清除截止日期" : "清除日程") {
                    apply(mode == .deadline ? .deadline(nil) : .day(.clear), dismiss: true)
                }
                .disabled(mode == .deadline ? working.deadline == nil : working.day == .clear && working.reminder == nil)
                Spacer()
                Button("完成", action: close).accessibilityIdentifier("scheduleDismiss")
            }.font(.callout)
        }
        .alert("无法保存日程", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") {}
        } message: { Text(errorMessage ?? "") }
    }

    private var dayHeight: CGFloat {
        #if os(macOS)
        25
        #else
        44
        #endif
    }

    private func monthButton(_ delta: Int) -> some View {
        Button { displayedDay = month.offset(delta).start } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .frame(minWidth: 27, minHeight: dayHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "上个月" : "下个月")
        .accessibilityIdentifier(delta < 0 ? "schedulePreviousMonth" : "scheduleNextMonth")
    }

    private func dayButton(_ date: Date) -> some View {
        let selected = chosenDay.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        let today = calendar.isDateInToday(date)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return Button {
            apply(mode == .deadline ? .deadline(date) : .day(.date(date)), dismiss: true)
        } label: {
            Text("\(parts.day ?? 0)").font(.callout)
                .foregroundStyle(selected ? Color.white : today ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, minHeight: dayHeight)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(parts.year ?? 0)年\(parts.month ?? 0)月\(parts.day ?? 0)日"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(String(format: "scheduleDate.%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
    }

    private func shortcut(_ name: String, icon: String, color: Color, day: ScheduleBucket) -> some View {
        Button {
            apply(.day(day), dismiss: true)
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(color).frame(width: 19)
                Text(name)
                Spacer()
                if working.day == day { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }.frame(minHeight: dayHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(day == .today ? "scheduleToday" : day == .evening ? "scheduleEvening" : "scheduleSomeday")
    }

    private var reminderRow: some View {
        HStack {
            if let reminder = working.reminder {
                Label("提醒事项", systemImage: "bell")
                Spacer()
                DatePicker("提醒时间", selection: Binding(get: { working.reminder ?? reminder },
                                                   set: { apply(.reminder($0), dismiss: false) }),
                           displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .accessibilityIdentifier("scheduleReminderTime")
                Button { apply(.reminder(nil), dismiss: false) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除提醒")
            } else {
                Button {
                    let date = chosenDay ?? .now
                    let clock = TaskSchedule.initialReminder(on: date, calendar: calendar)
                    apply(.reminder(clock), dismiss: false)
                } label: {
                    HStack { Label("提醒事项", systemImage: "bell"); Spacer(); Image(systemName: "plus") }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("scheduleAddReminder")
            }
        }.frame(minHeight: dayHeight)
    }

    private func apply(_ edit: ScheduleEdit, dismiss: Bool) {
        do {
            try onEdit(edit)
            working.update(edit, calendar: calendar)
            if dismiss { close() }
        } catch { errorMessage = error.localizedDescription }
    }
}
