import SwiftUI
import SwiftData

struct Draft: Equatable {
    struct ChecklistLine: Equatable, Identifiable {
        let id = UUID()
        var title = ""
    }

    var title = ""
    var note = ""
    var schedule = ScheduleBucket.clear
    var tags: [String] = []
    var tagInput = ""
    var checklist: [ChecklistLine] = []

    init(target: NavTarget) {
        switch target {
        case .smart(.today): schedule = .today
        case .smart(.upcoming): schedule = .tomorrow
        case .smart(.someday): schedule = .someday
        case .tag(let name): tags = [name]
        default: break
        }
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func finishTag() {
        let name = tagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, !tags.contains(name) { tags.append(name) }
        tagInput = ""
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
        finishTag()
        let item = Item(title: trimmedTitle, kind: .todo, parent: parent)
        let siblings = parent?.liveChildren ?? items.filter { $0.parent == nil && !$0.isInTrash }
        item.sortIndex = (siblings.map(\.sortIndex).min() ?? 0) - 1024
        item.notes = note
        item.isFlagged = destination == .smart(.flagged)
        switch schedule {
        case .today, .evening:
            item.startDate = Date()
            item.isEvening = schedule == .evening
        case .tomorrow:
            item.startDate = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
        case .someday: item.isSomeday = true
        case .clear: break
        }
        context.insert(item)
        var createdTags: [Tag] = []
        for name in tags {
            if let existing = allTags.first(where: { $0.name == name }) {
                item.tags.append(existing)
            } else {
                let tag = Tag(name: name)
                context.insert(tag)
                createdTags.append(tag)
                item.tags.append(tag)
            }
        }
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
            for tag in createdTags { context.delete(tag) }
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
    @FocusState private var tagFocused: Bool
    @FocusState private var focusedChecklistID: UUID?
    @State private var showsTagInput = false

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
                if showsTagInput || !draft.tagInput.isEmpty {
                    TextField("输入标签，按回车添加", text: $draft.tagInput)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .focused($tagFocused)
                        .onAppear { tagFocused = true }
                        .onSubmit { draft.finishTag() }
                }
                if !draft.tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(draft.tags, id: \.self) { name in
                                Text("#" + name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }

                HStack(spacing: 5) {
                    Menu {
                        ForEach(ScheduleBucket.allCases) { bucket in
                            Button(bucket.title) { draft.schedule = bucket }
                        }
                    } label: {
                        Label(draft.schedule == .clear ? "日程" : draft.schedule.title, systemImage: "calendar")
                            .font(.callout)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    Spacer(minLength: 0)
                    iconButton("tag", label: "添加标签") {
                        showsTagInput = true
                        tagFocused = true
                    }
                    iconButton("checklist", label: allowsChecklist ? "添加检查项" : "最多 5 层，无法添加检查项", action: addChecklistLine)
                        .disabled(!allowsChecklist)
                    iconButton("text.alignleft", label: "编辑备注") { noteFocused = true }
                }
                .foregroundStyle(.secondary)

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
            if !noteFocused && !tagFocused && focusedChecklistID == nil {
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
