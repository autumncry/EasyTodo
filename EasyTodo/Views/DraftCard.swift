import SwiftUI
import SwiftData

struct Draft: Equatable {
    struct ChecklistLine: Equatable, Identifiable {
        let id = UUID()
        var title = ""
    }

    var title = ""
    var note = ""
    var schedule = TaskSchedule()
    var tags: [String] = []
    var checklist: [ChecklistLine] = []

    init(target: NavTarget) {
        switch target {
        case .smart(.today): schedule.day = .today
        case .smart(.upcoming): schedule.day = .tomorrow
        case .smart(.someday): schedule.day = .someday
        case .tag(let name): tags = [name]
        default: break
        }
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func toggleTag(_ name: String) {
        let key = TaskTags.key(name)
        guard !key.isEmpty else { return }
        if tags.contains(where: { TaskTags.key($0) == key }) {
            tags.removeAll { TaskTags.key($0) == key }
        } else {
            tags.append(TaskTags.clean(name))
        }
    }

    enum SaveError: LocalizedError {
        case emptyTitle, unavailableList, completedParent

        var errorDescription: String? {
            switch self {
            case .emptyTitle: return "请输入待办标题。"
            case .unavailableList: return "当前列表已不可用。草稿仍然保留。"
            case .completedParent: return "上级条目已完成。请先取消完成，再保存这份草稿。"
            }
        }
    }

    mutating func save(in destination: NavTarget, under explicitParentID: UUID? = nil, items: [Item], allTags: [Tag],
                       context: ModelContext) throws -> Item {
        guard !trimmedTitle.isEmpty else { throw SaveError.emptyTitle }
        let parentID: UUID?
        if let explicitParentID {
            parentID = explicitParentID
        } else if case .node(let id) = destination {
            parentID = id
        } else {
            parentID = nil
        }
        let parent: Item?
        if let id = parentID {
            guard let destinationItem = items.first(where: { $0.id == id && !$0.isInTrash }),
                  destinationItem.kind.canContainChildren else {
                throw SaveError.unavailableList
            }
            guard destinationItem.isOpen else { throw SaveError.completedParent }
            parent = destinationItem
        } else {
            parent = nil
        }

        let hasChecklist = checklist.contains { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        try ItemActions.validateAddition(.todo, under: parent, withChecklist: hasChecklist)
        var tagCatalog = try TaskTags(context: context)
        let item = Item(title: trimmedTitle, kind: .todo, parent: parent)
        let siblings = parent?.liveChildren ?? items.filter { $0.parent == nil && !$0.isInTrash }
        item.sortIndex = (siblings.map(\.sortIndex).min() ?? 0) - 1024
        item.notes = note
        item.isFlagged = destination == .smart(.flagged)
        schedule.applyToNewItem(item)
        context.insert(item)
        item.tags = tagCatalog.resolve(tags, context: context)
        for (index, line) in checklist.enumerated() {
            let title = line.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let child = Item(title: title, kind: .checklist, parent: item)
            child.sortIndex = Double(index + 1) * 1024
            context.insert(child)
        }
        do {
            try context.save()
        } catch {
            context.delete(item)
            for tag in tagCatalog.inserted { context.delete(tag) }
            throw error
        }
        return item
    }
}

struct DraftCard: View {
    @Binding var draft: Draft
    var titleFocused: FocusState<Bool>.Binding
    var parentTitle: String?
    var taskDepth: Int = 1
    var allowsChecklist = true
    let onSubmit: () -> Void
    let onCancel: () -> Void

    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #else
    @FocusState private var phoneTitleFocused: Bool
    #endif
    @FocusState private var noteFocused: Bool
    @FocusState private var focusedChecklistID: UUID?
    @State private var showsTags = false

    var body: some View {
        #if os(macOS)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        fields
            .padding(14)
            .background {
                shape.fill(.background)
                    .overlay { if colorScheme == .dark { shape.fill(.white.opacity(0.06)) } }
                    .overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1) }
            }
            .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
            .onExitCommand(perform: onCancel)
        #else
        fields
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        #endif
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let parentTitle {
                Label(parentTitle, systemImage: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, titleInset)
                    .accessibilityLabel("父项：\(parentTitle)")
            }
            HStack(spacing: 8) {
                TaskHierarchyMarker(depth: taskDepth)
                    .frame(width: markerColumn)
                    .accessibilityHidden(true)
                TextField(parentTitle == nil ? "新建待办事项" : "新建子待办", text: $draft.title)
                    .textFieldStyle(.plain)
                    .modifier(TaskTitleFont(depth: taskDepth))
                    .accessibilityLabel("待办标题")
                    .accessibilityIdentifier("composeTitle")
                    #if os(macOS)
                    .focused(titleFocused)
                    #else
                    .focused($phoneTitleFocused)
                    #endif
                    .submitLabel(.done)
                    .onSubmit(onSubmit)
            }

            TextField("备注", text: $draft.note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...8)
                .padding(.leading, titleInset)
                .focused($noteFocused)

            if !draft.checklist.isEmpty || allowsChecklist {
                checklistFields
                    .padding(.leading, ChecklistFormRowMetrics.childInset(parentDepth: taskDepth))
            }

            VStack(alignment: .leading, spacing: 9) {
                if !draft.tags.isEmpty {
                    TaskTagChips(names: draft.tags) { draft.toggleTag($0) }
                }

                HStack(spacing: 5) {
                    SchedulePickerButton(schedule: draft.schedule, onEdit: { draft.schedule.update($0) }) {
                        Label(draft.schedule.summary, systemImage: "calendar").font(.callout)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("draftSchedule")
                    .help("安排日程")
                    Spacer(minLength: 0)
                    iconButton("tag", label: "编辑标签") { showsTags = true }
                        .accessibilityIdentifier("composeTags")
                        .popover(isPresented: $showsTags) {
                            TagPicker(selected: { draft.tags }, toggle: { draft.toggleTag($0) })
                        }
                    iconButton("checklist", label: allowsChecklist ? "添加检查项" : "最多 5 层，无法添加检查项", action: addChecklistLine)
                        .disabled(!allowsChecklist)
                    iconButton("text.alignleft", label: "编辑备注") { noteFocused = true }
                    SchedulePickerButton(schedule: draft.schedule, mode: .deadline, onEdit: { draft.schedule.update($0) }) {
                        Image(systemName: "flag.checkered")
                            .frame(minWidth: 24, minHeight: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("截止日期").help("截止日期")
                    .accessibilityIdentifier("draftDeadline")

                }
                .foregroundStyle(.secondary)

                if let deadline = draft.schedule.deadline {
                    SchedulePickerButton(schedule: draft.schedule, mode: .deadline, onEdit: { draft.schedule.update($0) }) {
                        Label("截止日期 " + TaskSchedule.dateLabel(deadline), systemImage: "flag.checkered")
                            .font(.callout)
                    }.buttonStyle(.plain)
                }
                #if os(macOS)
                HStack(spacing: 10) {
                    Spacer()
                    Button("取消", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    Button("完成", action: onSubmit)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmedTitle.isEmpty)
                        .accessibilityIdentifier("saveTodo")
                }
                .controlSize(.small)
                #endif
            }
            .padding(.leading, titleInset)
        }
        #if os(macOS)
        .task { titleFocused.wrappedValue = true }
        #else
        .defaultFocus($phoneTitleFocused, true)
        .task {
            // The sheet gets its own focus scope after its presentation transition.
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            if !noteFocused && !showsTags && focusedChecklistID == nil {
                phoneTitleFocused = true
            }
        }
        #endif
    }

    private let markerColumn: CGFloat = 24
    private var titleInset: CGFloat { markerColumn + 8 }
    private var checklistDepth: Int { taskDepth + 1 }

    private var checklistFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach($draft.checklist) { $line in
                ChecklistFormRow {
                    HStack(spacing: 8) {
                        draftChecklistMarker
                        TextField("检查项", text: $line.title)
                            .textFieldStyle(.plain)
                            .modifier(TaskTitleFont(depth: checklistDepth))
                            .focused($focusedChecklistID, equals: line.id)
                            .onSubmit { addChecklistLine() }
                        Button {
                            draft.checklist.removeAll { $0.id == line.id }
                        } label: {
                            Image(systemName: "xmark").font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("移除检查项")
                    }
                }
            }
            if allowsChecklist && draft.checklist.last?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true {
                ChecklistFormRow {
                    Button(action: addChecklistLine) {
                        HStack(spacing: 8) {
                            draftChecklistMarker
                            Text("新增检查项")
                                .modifier(TaskTitleFont(depth: checklistDepth))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: ChecklistFormRowMetrics.height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("composeAddChecklist")
                }
            }
            Divider().accessibilityHidden(true)
        }
    }

    private var draftChecklistMarker: some View {
        TaskHierarchyMarker(depth: checklistDepth)
            .frame(width: markerColumn)
            .accessibilityHidden(true)
    }

    private func addChecklistLine() {
        guard allowsChecklist else { return }
        if let last = draft.checklist.last, last.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            focusedChecklistID = last.id
            return
        }
        let line = Draft.ChecklistLine()
        draft.checklist.append(line)
        focusedChecklistID = line.id
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                #if os(macOS)
                .frame(width: 26, height: 24)
                #else
                .frame(minWidth: 38, minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}


// Used by both editable checklists so separators and tap targets line up.
enum ChecklistFormRowMetrics {
    #if os(macOS)
    static let height: CGFloat = 30
    #else
    static let height: CGFloat = 44
    #endif

    static func childInset(parentDepth: Int) -> CGFloat {
        let parentLevel = max(1, parentDepth)
        return TaskHierarchyAppearance.indent(for: parentLevel) - TaskHierarchyAppearance.indent(for: parentLevel - 1)
    }
}

struct ChecklistFormRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().accessibilityHidden(true)
            content()
                .frame(maxWidth: .infinity, minHeight: ChecklistFormRowMetrics.height, alignment: .leading)
        }
    }
}
