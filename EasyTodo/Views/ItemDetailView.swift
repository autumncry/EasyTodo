import SwiftUI
import SwiftData

struct ItemDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.showTaskNotice) private var showTaskNotice
    @Bindable var item: Item
    let allTags: [Tag]
    let containers: [Item]
    var onClose: () -> Void = {}

    @FocusState private var notesFocused: Bool
    @FocusState private var newChecklistFocused: Bool
    @StateObject private var checklistReorder = TaskReorderSession()
    @State private var newChecklist = ""
    @State private var newTagName = ""
    @State private var trashRemoval: TrashRemoval?
    @State private var moveError: String?

    private var checklist: [Item] {
        item.children.filter {
            $0.kind == .checklist && (item.isArchived ? $0.isArchived : $0.isVisibleInActiveLists)
        }
            .sorted(by: ItemOrdering.precedes)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    breadcrumb

                    HStack(alignment: .top, spacing: 10) {
                        CompletionControl(item: item)

                        TextField("标题", text: item.editing(\.title), axis: .vertical)
                            .modifier(TaskTitleFont(for: item))
                            .strikethrough(item.isCompleted)
                            .textFieldStyle(.plain)
                    }

                    .disabled(item.isInTrash)

                    notesBlock.disabled(item.isInTrash)
                    checklistBlock.disabled(item.isInTrash)

                    if !item.tags.isEmpty {
                        FlowTags(tags: item.tags) { tag in
                            item.tags.removeAll { $0.id == tag.id }
                            item.touch()
                            try? context.save()
                        }
                        .disabled(item.isInTrash)
                    }

                    if !item.isInTrash { scheduleLine }
                }
                .padding(20)
            }
            Divider()
            if item.isInTrash {
                HStack(spacing: 14) {
                    Button {
                        ItemActions.restore(item, context: context)
                        onClose()
                    } label: {
                        Label("恢复", systemImage: "arrow.uturn.backward")
                    }
                    Button("彻底删除…", role: .destructive) {
                        trashRemoval = .item(item.id, item.title)
                    }
                }
                .padding(10)
            } else {
                bottomBar
            }
        }
        .confirmTrashRemoval($trashRemoval) { _ in onClose() }
        .alert("无法移动条目", isPresented: Binding(
            get: { moveError != nil }, set: { if !$0 { moveError = nil } }
        )) { Button("好") {} } message: { Text(moveError ?? "") }
        .navigationTitle("")
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            if let parent = item.parent {
                Image(systemName: parent.kind.symbol).font(.caption)
                Text(parent.title).font(.caption)
            } else {
                Image(systemName: "tray").font(.caption)
                Text("收件箱").font(.caption)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("关闭详情")
        }
        .foregroundStyle(.secondary)
    }

    private var notesBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("备注")
                .font(.caption)
                .foregroundStyle(.secondary)
                .onTapGesture { notesFocused = true }
                .accessibilityHidden(true)
            TextEditor(text: item.editing(\.notes))
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 90)
                .focused($notesFocused)
                .accessibilityLabel("备注")
                .accessibilityIdentifier("itemNotes")
                .onChange(of: notesFocused) { _, focused in
                    if !focused { savePendingEdits() }
                }
                .onDisappear(perform: savePendingEdits)
        }
    }

    private func savePendingEdits() {
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            showTaskNotice("更改未保存：" + error.localizedDescription)
        }
    }

    @ViewBuilder private var checklistBlock: some View {
        let showNewLine = item.kind.canContainChildren && !item.isInTrash
        if !checklist.isEmpty || showNewLine {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(checklist) { child in
                    ChecklistFormRow {
                        ChecklistRowView(item: child, reorderSession: checklistReorder)
                    }
                    .modifier(TaskRowDrop(item: child, session: checklistReorder, section: "checklist"))
                }
                if showNewLine {
                    ChecklistFormRow { newChecklistLine }
                }
                Divider().accessibilityHidden(true)
            }
            // The drag handle already offsets a live row's circle to the right.
            .padding(.leading, max(0, ChecklistFormRowMetrics.childInset(parentDepth: item.listDepth) - checklistGripWidth))
        }
    }

    private var checklistGripWidth: CGFloat {
        guard !item.isArchived else { return 0 }
        #if os(macOS)
        return 14
        #else
        return 25
        #endif
    }

    private var newChecklistLine: some View {
        let allowed = ItemActions.canAdd(.checklist, under: item)
        let depth = max(2, item.listDepth + 1)
        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                if checklistGripWidth > 0 { Color.clear.frame(width: checklistGripWidth) }
                TaskHierarchyMarker(depth: depth)
                    .opacity(allowed ? 1 : 0)
                    .frame(width: ChecklistFormRowMetrics.height, height: ChecklistFormRowMetrics.height)
            }
            .contentShape(Rectangle())
            .onTapGesture { if allowed { newChecklistFocused = true } }
            .accessibilityHidden(true)
            TextField(allowed ? "新增检查项" : "已达层级上限（5 层）", text: $newChecklist)
                .textFieldStyle(.plain)
                .modifier(TaskTitleFont(depth: depth))
                .disabled(!allowed)
                .focused($newChecklistFocused)
                .accessibilityIdentifier("detailAddChecklist")
                .onSubmit {
                    let name = newChecklist.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    if ItemActions.addChecklistItem(to: item, title: name, context: context) {
                        newChecklist = ""
                    }
                }
        }
    }

    private var scheduleLine: some View {
        HStack(spacing: 12) {
            if let label = RowFormatting.dateLabel(for: item) {
                Label(label, systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item.isFlagged {
                Label("已加旗帜", systemImage: "flag.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button("清除日程") { ItemActions.schedule(item, bucket: .clear, context: context) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(item.startDate == nil ? 0 : 1)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 22) {
            Menu {
                ForEach(ScheduleBucket.allCases) { bucket in
                    Button(bucket.title) { ItemActions.schedule(item, bucket: bucket, context: context) }
                }
            } label: {
                Image(systemName: "calendar")
            }

            Menu {
                ForEach(allTags, id: \.id) { tag in
                    Button("#" + tag.name) {
                        ItemActions.addTag(named: tag.name, to: item, allTags: allTags, context: context)
                    }
                }
                Divider()
                TextField("新标签", text: $newTagName)
                Button("添加") {
                    ItemActions.addTag(named: newTagName, to: item, allTags: allTags, context: context)
                    newTagName = ""
                }
            } label: {
                Image(systemName: "tag")
            }

            Button { ItemActions.toggleFlag(item, context: context) } label: {
                Image(systemName: item.isFlagged ? "flag.fill" : "flag")
                    .foregroundStyle(item.isFlagged ? Color.orange : Color.primary)
            }

            Menu {
                ItemMoveActions(item: item, containers: containers) { moveError = $0.localizedDescription }
            } label: {
                Image(systemName: "arrow.turn.down.right")
            }
            .accessibilityLabel("移动条目")

            if item.kind.canContainChildren {
                Button {
                    ItemActions.addChecklistItem(to: item, title: "新检查项", context: context)
                } label: {
                    Image(systemName: "checklist")
                }
                .disabled(!ItemActions.canAdd(.checklist, under: item))
                .help("新增检查项，任务层级最多 5 层")
            }

            Spacer()

            Button(role: .destructive) {
                ItemActions.softDelete(item, context: context)
            } label: {
                Image(systemName: "trash")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 15))
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

struct ChecklistRowView: View {
    @Environment(\.modelContext) private var context
    @Bindable var item: Item
    let reorderSession: TaskReorderSession

    var body: some View {
        HStack(spacing: 8) {
            CompletionControl(item: item, reorderSession: reorderSession, section: "checklist")
            TextField("检查项", text: item.editing(\.title))
                .modifier(TaskTitleFont(for: item))
                .textFieldStyle(.plain)
                .strikethrough(item.isCompleted)
                .foregroundStyle(item.isCompleted ? .secondary : .primary)
            Button { ItemActions.softDelete(item, context: context) } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除检查项")
        }
    }
}

struct FlowTags: View {
    let tags: [Tag]
    var onRemove: (Tag) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tags) { tag in
                HStack(spacing: 3) {
                    Text("#" + tag.name)
                    Button { onRemove(tag) } label: { Image(systemName: "xmark").font(.system(size: 8)) }
                        .buttonStyle(.plain)
                }
                .font(.caption)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }
        }
    }
}

private extension Item {
    /// Stamp edits made by a text control. Updating this model during a merge must
    /// never create a new local revision just because its detail panel is open.
    func editing(_ field: ReferenceWritableKeyPath<Item, String>) -> Binding<String> {
        Binding(
            get: { self[keyPath: field] },
            set: { self.editText(field, to: $0) }
        )
    }
}


struct ItemMoveActions: View {
    @Environment(\.modelContext) private var context
    let item: Item
    let containers: [Item]
    let onFailure: (Error) -> Void

    private var isSidebarItem: Bool { item.kind == .area || item.kind == .project }

    var body: some View {
        Button(isSidebarItem ? "顶层" : "收件箱") { move(to: nil) }
        if item.kind != .area {
            let kind: ItemKind = item.kind == .project ? .area : .project
            ForEach(containers.filter { !$0.isInTrash && $0.kind == kind && ItemActions.canReparent(item, to: $0) }, id: \.id) { target in
                Button(target.title) { move(to: target) }
            }
        }
    }

    private func move(to parent: Item?) {
        if isSidebarItem {
            do {
                try SidebarOrganization(items: containers).move(item, to: .endOf(parent?.id), context: context)
            } catch { onFailure(error) }
        } else {
            ItemActions.reparent(item, to: parent, context: context)
        }
    }
}

enum TrashRemoval {
    case item(UUID, String)
    case all

    var title: String {
        switch self {
        case .item(_, let title): return "彻底删除“\(title)”？"
        case .all: return "清空回收站？"
        }
    }

    var message: String {
        switch self {
        case .item: return "此条目和仍在回收站的子项将被永久删除，无法恢复。"
        case .all: return "回收站内的全部条目（包括子项）将被永久删除，无法恢复。"
        }
    }
}

extension View {
    func confirmTrashRemoval(_ request: Binding<TrashRemoval?>,
                             didRemove: @escaping (TrashRemoval) -> Void) -> some View {
        modifier(TrashRemovalConfirmation(request: request, didRemove: didRemove))
    }
}

private struct TrashRemovalConfirmation: ViewModifier {
    @Environment(\.modelContext) private var context
    @Binding var request: TrashRemoval?
    let didRemove: (TrashRemoval) -> Void
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .alert(request?.title ?? "", isPresented: Binding(
                get: { request != nil }, set: { if !$0 { request = nil } }
            ), presenting: request) { action in
                Button("取消", role: .cancel) {}
                Button("彻底删除", role: .destructive) { remove(action) }
            } message: { Text($0.message) }
            .alert("删除失败", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) { Button("好") {} } message: { Text(errorMessage ?? "") }
    }

    private func remove(_ action: TrashRemoval) {
        do {
            switch action {
            case .item(let id, _):
                let query = FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })
                guard let item = try context.fetch(query).first, item.isInTrash else { return }
                try ItemActions.permanentlyDelete(item, context: context)
            case .all:
                try ItemActions.emptyTrash(context: context)
            }
            didRemove(action)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
