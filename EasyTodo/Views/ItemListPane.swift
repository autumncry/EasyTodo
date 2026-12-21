import SwiftUI
import SwiftData

struct ItemListPane: View {
    @State private var renameRequest: SidebarListRequest?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var context
    @Environment(\.showTaskNotice) private var showTaskNotice
    let target: NavTarget
    let items: [Item]
    let allTags: [Tag]
    @Binding var selectedItemID: UUID?
    @Binding var collapsed: Set<UUID>
    var activateRow: ((UUID) -> Void)?

    @StateObject private var reorderSession = TaskReorderSession()
    @State private var expandedResults: Set<UUID> = []
    @State private var collapsedArchive: Set<UUID> = []
    @State private var drafts: [ComposerLocation: Draft] = [:]
    @State private var activeLocations: [NavTarget: ComposerLocation] = [:]
    @FocusState private var draftTitleFocused: Bool
    @State private var tagPickerItem: Item?
    @State private var searchText: String = ""
    @State private var isSearching = false
    @FocusState private var searchFocused: Bool

    private var node: Item? {
        if case .node(let id) = target { return items.first(where: { $0.id == id }) }
        return nil
    }

    private var title: String {
        if let node { return node.title }
        return target.title
    }

    private var usesFilteredTree: Bool {
        isCrossList || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sections: [RowSection] {
        if target == .smart(.logbook) {
            return SmartListQuery.completedSections(in: items, collapsed: collapsedArchive, query: searchText)
        }
        return usesFilteredTree ? FilteredOutline.sections(baseSections, expanded: expandedResults) : baseSections
    }

    private var baseSections: [RowSection] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            let matched = items.filter { $0.isVisibleInActiveLists && $0.title.lowercased().contains(query) }
            return [RowSection(id: "search", title: "\(matched.count) 条结果",
                               rows: matched.sorted(by: ItemOrdering.precedes)
                                   .map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: false) })]
        }
        switch target {
        case .smart(.today):
            return SmartListQuery.todaySections(in: items)
        case .smart(let list):
            let matched = SmartListQuery.items(for: list, in: items)
            return [RowSection(id: list.rawValue, title: nil,
                               rows: matched.sorted(by: ItemOrdering.precedes)
                                   .map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: false) })]
        case .tag(let name):
            let matched = items.filter { $0.isVisibleInActiveLists && $0.tags.contains(where: { TaskTags.key($0.name) == TaskTags.key(name) }) }
            return [RowSection(id: "tag", title: nil,
                               rows: matched.sorted(by: ItemOrdering.precedes)
                                   .map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: false) })]
        case .trash:
            let matched = items.filter { $0.isInTrash && $0.parent?.isInTrash != true }
            return [RowSection(id: "trash", title: nil,
                               rows: matched.map { FlatRow(id: $0.id, item: $0, depth: 0, hasChildren: false) })]
        case .node:
            guard let node else { return [] }
            var rows: [FlatRow] = []
            for child in node.activeChildren {
                child.flattenRows(collapsed: collapsed, depth: 0, into: &rows)
            }
            return [RowSection(id: node.id.uuidString, title: nil, rows: rows)]
        }
    }

    private enum ListAnchor { case draft, search }
    private struct ComposerLocation: Hashable, Identifiable {
        let list: NavTarget
        var parentID: UUID?
        var id: Self { self }
    }
    @State private var sheet: ComposerLocation?
    @State private var requestedAnchor = ListAnchor.draft
    @State private var scrollRequest = 0
    @State private var errorMessage: String?
    @State private var trashRemoval: TrashRemoval?
    @State private var scheduledRow: Item?
    @State private var appliedLaunchPreset = false

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                pageHeader
                #if os(macOS)
                list
                desktopActionBar
                #else
                list.overlay(alignment: .bottomTrailing) {
                    if canCreate {
                        Button { startDraft() } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 54, height: 54)
                                .background(Color.blue, in: Circle())
                                .shadow(color: .black.opacity(0.17), radius: 5, y: 3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("新建待办")
                        .accessibilityIdentifier("newTodo")
                        .padding(.trailing, 20)
                        .padding(.bottom, 15)
                    }
                }
                #endif
            }
            .onChange(of: scrollRequest) {
                proxy.scrollTo(requestedAnchor, anchor: .top)
                if requestedAnchor == .draft { draftTitleFocused = true }
                else { searchFocused = true }
            }
        }
        #if os(macOS)
        .navigationTitle("")
        .focusedSceneValue(\.easyTodoListCommands,
                           EasyTodoListCommands(canCreate: canCreate, create: startDraft, search: startSearch))
        #else
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: startSearch) { Label("查找", systemImage: "magnifyingglass") }
                    .keyboardShortcut("k")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu { moreActions } label: { Label("更多操作", systemImage: "ellipsis") }
                    .popover(item: $tagPickerItem) { ItemTagPicker(item: $0) }
            }
            if target != .trash {
                ToolbarItem(placement: .topBarTrailing) { archiveButton }
            }
        }
        .sheet(item: $sheet) { editor in
            NavigationStack {
                ScrollView {
                    draftCard(for: editor)
                }
                .navigationTitle(editor.parentID == nil ? "新建待办" : "新建子待办")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { cancelDraft(for: editor) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { commitDraft(for: editor) }
                            .disabled(drafts[editor]?.trimmedTitle.isEmpty ?? true)
                            .accessibilityIdentifier("saveTodo")
                    }
                }
            }
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled(drafts[editor] != Draft(target: editor.list))
            .alert("无法保存待办", isPresented: errorShown(inSheet: true)) { Button("好") {} } message: {
                Text(errorMessage ?? "")
            }
        }
        #endif
        .popover(item: $scheduledRow) { item in
            SchedulePickerPanel(schedule: TaskSchedule(item), onEdit: { edit in
                try ItemActions.updateSchedule(item, edit: edit, context: context)
            }, close: { scheduledRow = nil })
        }
        .alert("无法保存更改", isPresented: errorShown(inSheet: false)) { Button("好") {} } message: {
            Text(errorMessage ?? "")
        }
        .confirmTrashRemoval($trashRemoval) { request in
            switch request {
            case .all: selectedItemID = nil
            case .item(let id, _): if selectedItemID == id { selectedItemID = nil }
            }
        }
        .onChange(of: selectedItem?.id) { previous, current in
            if let previous, previous == selectedItemID, current == nil { selectedItemID = nil }
        }
        .onAppear {
            guard !appliedLaunchPreset else { return }
            appliedLaunchPreset = true
            if UserDefaults.standard.bool(forKey: "presetNew") { startDraft() }
        }
        .sheet(item: $renameRequest) { request in
            SidebarListForm(request: request, items: items)
        }
        .onChange(of: target) {
            searchText = ""
            isSearching = false
        }
        #if os(macOS)
        .onOpenURL { url in
            if WidgetDestination(url: url) != nil && isSearching { closeSearch() }
        }
        #endif
    }

    private func errorShown(inSheet: Bool) -> Binding<Bool> {
        Binding(get: { errorMessage != nil && (sheet != nil) == inSheet },
                set: { if !$0 { errorMessage = nil } })
    }

    private var canCreate: Bool {
        switch target {
        case .trash, .smart(.logbook): return false
        case .node: return node?.kind.canContainChildren == true && node?.isOpen == true && ItemActions.canAdd(.todo, under: node)
        default: return true
        }
    }

    private func draftCard(for location: ComposerLocation) -> some View {
        let binding = Binding(get: { drafts[location] ?? Draft(target: location.list) },
                              set: { drafts[location] = $0 })
        let parentID: UUID?
        if let explicit = location.parentID { parentID = explicit }
        else if case .node(let id) = location.list { parentID = id }
        else { parentID = nil }
        let parent = parentID.flatMap { id in items.first { $0.id == id } }
        let parentTitle = location.parentID.map { _ in parent?.title ?? "原父项" }
        return DraftCard(draft: binding, titleFocused: $draftTitleFocused, parentTitle: parentTitle,
                         taskDepth: (parent?.listDepth ?? 0) + 1,
                         allowsChecklist: ItemActions.canAdd(.todo, under: parent, withChecklist: true),
                         onSubmit: { commitDraft(for: location) },
                         onCancel: { cancelDraft(for: location) })
            .id(location)
    }

    private var selectedItem: Item? {
        guard let id = selectedItemID else { return nil }
        return items.first(where: { $0.id == id })
    }

    #if os(macOS)
    private var desktopActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            GeometryReader { geometry in
                let slotWidth = geometry.size.width / 5
                HStack(spacing: 0) {
                    barButton("plus", label: "新建待办", width: slotWidth, action: startDraft)
                            .accessibilityIdentifier("newTodo")
                        .disabled(!canCreate)
                    SchedulePickerButton(schedule: selectedItem.map { TaskSchedule($0) } ?? TaskSchedule(), onEdit: { edit in
                        if let selectedItem { try ItemActions.updateSchedule(selectedItem, edit: edit, context: context) }
                    }) { barIcon("calendar", width: slotWidth) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("listSchedule")
                    .disabled(selectedItem?.isInTrash != false)
                    .accessibilityLabel("安排日程")
                    .help("安排日程")
                    Menu { moveActions } label: { barIcon("tray.and.arrow.down", width: slotWidth) }
                        .disabled(selectedItem?.isInTrash != false)
                        .accessibilityLabel("移动待办")
                        .help("移动待办")
                    Menu { moreActions } label: { barIcon("ellipsis", width: slotWidth) }
                        .popover(item: $tagPickerItem) { ItemTagPicker(item: $0) }
                        .accessibilityLabel("更多操作")
                        .help("更多操作")
                    barButton("magnifyingglass", label: "查找", width: slotWidth, action: startSearch)
                    }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 46)
        }
    }

    private func barIcon(_ name: String, width: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .regular))
            .frame(width: width, height: 46)
            .contentShape(Rectangle())
    }

    private func barButton(_ symbol: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) { barIcon(symbol, width: width) }.accessibilityLabel(label).help(label)
    }
    #endif

    @ViewBuilder private var moveActions: some View {
        if let selectedItem {
            ItemMoveActions(item: selectedItem, containers: items) { errorMessage = $0.localizedDescription }
        }
    }

    private var newProjectArea: Item? {
        guard let node, !node.isInTrash else { return nil }
        return node.kind == .area ? node : SidebarOrganization(items: items).area(of: node)
    }

    @ViewBuilder private var moreActions: some View {
        if let node, node.kind == .project || node.kind == .area {
            Button("重命名" + node.kind.title + "…") { renameRequest = SidebarListRequest(renaming: node) }
        }
        if target == .trash {
            Button("清空回收站…", role: .destructive) { trashRemoval = .all }
                .disabled(!items.contains(where: \.isInTrash))
        }
        Button("新建项目") {
            do {
                let project = try ItemActions.add(title: "新项目", kind: .project, parent: newProjectArea, context: context)
                selectedItemID = project.id
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .disabled(!canCreate)
        if !resumableDrafts.isEmpty {
            Menu("继续草稿") {
                ForEach(resumableDrafts) { location in
                    Button(draftLabel(for: location)) { presentDraft(at: location) }
                }
            }
        }
        if let item = selectedItem {
            Divider()
            if item.isInTrash {
                Button("恢复待办") { restore(item) }
                Button("彻底删除…", role: .destructive) { trashRemoval = .item(item.id, item.title) }
            } else {
                childDraftAction(for: item)
                Menu("移动到") { moveActions }
                Button("编辑标签…") { tagPickerItem = item }
                Button("复制标题") {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.title, forType: .string)
                    #else
                    UIPasteboard.general.string = item.title
                    #endif
                }
                Button("移到回收站", role: .destructive) {
                    ItemActions.softDelete(item, context: context)
                    selectedItemID = nil
                }
            }
        }
    }

    private var listSelection: Binding<UUID?> {
        #if os(macOS)
        // Pointer activation waits for the system's single/double-click decision.
        // A native table selection on mouse-down must not open an inspector early.
        return Binding(get: { selectedItemID }, set: { next in
            if NSApp.currentEvent?.type == .keyDown { selectedItemID = next }
        })
        #else
        return $selectedItemID
        #endif
    }

    private func activate(_ item: Item) {
        if let activateRow { activateRow(item.id) }
        else { selectedItemID = item.id }
    }

    private var list: some View {
        List(selection: listSelection) {
            #if os(macOS)
            if let active = activeLocations[target], drafts[active] != nil {
                draftCard(for: active)
                    .id(ListAnchor.draft)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 8))
            }
            #endif

            if isSearching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索全部条目", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                        #if os(macOS)
                        .onExitCommand(perform: closeSearch)
                        #endif
                    Button(action: closeSearch) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 30, minHeight: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭搜索")
                    .accessibilityIdentifier("closeSearch")
                }
                .id(ListAnchor.search)
                .selectionDisabled()
                .listRowSeparator(.hidden)
            }

            ForEach(sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        if row.item.isInTrash {
                            trashedRow(row.item)
                        } else {
                            activeRow(row, section: section)
                        }
                    }
                } header: {
                    if let t = section.title { Text(t) }
                }
            }

            #if os(iOS)
            if canCreate {
                Color.clear
                    .frame(height: 65)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
            }
            #endif
        }
        .listStyle(.inset)
    }

    private func activeRow(_ row: FlatRow, section: RowSection) -> some View {
        ItemRowView(item: row.item,
                    depth: row.depth,
                    hasChildren: row.hasChildren,
                    isCollapsed: isCollapsed(row.id),
                    onToggleCollapse: { toggleCollapse(row.id) },
                    reorderSession: reorderSession, section: section.id,
                    sourcePath: row.sourcePath ?? (usesFilteredTree && row.depth == 0 ? row.item.parent?.title : nil),
                    onSelect: { activate(row.item) })
        .listRowSeparator(TaskHierarchyAppearance.markerDepth(for: row.item) > 1 ? .visible : .automatic, edges: .bottom)
        .modifier(TaskRowDrop(item: row.item, session: reorderSession, section: section.id))
        .tag(row.id)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            CompletionControl(item: row.item, appearance: .action)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { ItemActions.softDelete(row.item, context: context) } label: {
                Label("删除", systemImage: "trash")
            }
            Button { ItemActions.schedule(row.item, bucket: .tomorrow, context: context) } label: {
                Label("明天", systemImage: "calendar")
            }
            .tint(.gray)
            Button { ItemActions.toggleFlag(row.item, context: context) } label: {
                Label("旗帜", systemImage: "flag")
            }
            .tint(.orange)
        }
        .contextMenu {
            childDraftAction(for: row.item)
            CompletionControl(item: row.item, appearance: .action)
            Button("编辑标签…") { tagPickerItem = row.item }
            Button(row.item.isFlagged ? "取消旗帜" : "加旗帜") {
                ItemActions.toggleFlag(row.item, context: context)
            }
            Button("安排日程…") { scheduledRow = row.item }
            Divider()
            Button("缩进") { ItemActions.indent(row.item, context: context) }
                .disabled(!ItemActions.canIndent(row.item, context: context))
            Button("取消缩进") { ItemActions.outdent(row.item, context: context) }
            siblingOrderActions(for: row, in: section)
            Divider()
            Button("移到回收站", role: .destructive) {
                ItemActions.softDelete(row.item, context: context)
            }
        }
    }

    @ViewBuilder private func siblingOrderActions(for row: FlatRow, in section: RowSection) -> some View {
        if let index = section.rows.firstIndex(where: { $0.id == row.id }) {
            let previous = section.rows[..<index].last { ItemActions.canReorder(row.item, relativeTo: $0.item) }
            let next = section.rows.dropFirst(index + 1).first { ItemActions.canReorder(row.item, relativeTo: $0.item) }
            Button("上移") { move(row.item, relativeTo: previous?.item, after: false) }.disabled(previous == nil)
            Button("下移") { move(row.item, relativeTo: next?.item, after: true) }.disabled(next == nil)
        }
    }

    private func move(_ item: Item, relativeTo other: Item?, after: Bool) {
        guard let other else { return }
        do { try ItemActions.reorder(item, relativeTo: other, after: after, context: context) }
        catch { errorMessage = error.localizedDescription }
    }

    private func trashedRow(_ item: Item) -> some View {
        HStack(spacing: 9) {
            Button { activate(item) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "trash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(item.title)
                        .modifier(TaskTitleFont(for: item))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("恢复") { restore(item) }
                .buttonStyle(.borderless)
                .accessibilityLabel("恢复“\(item.title)”")
            Button(role: .destructive) { trashRemoval = .item(item.id, item.title) } label: {
                Image(systemName: "trash.slash")
                    .frame(minWidth: 26, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("彻底删除")
            .accessibilityLabel("彻底删除“\(item.title)”")
        }
        .padding(.vertical, 4)
        .tag(item.id)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { trashRemoval = .item(item.id, item.title) } label: {
                Label("彻底删除", systemImage: "trash.slash")
            }
            Button { restore(item) } label: {
                Label("恢复", systemImage: "arrow.uturn.backward")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button("恢复待办") { restore(item) }
            Button("彻底删除…", role: .destructive) { trashRemoval = .item(item.id, item.title) }
        }
    }

    private func restore(_ item: Item) {
        ItemActions.restore(item, context: context)
        if item.id == selectedItemID { selectedItemID = nil }
    }

    @ViewBuilder
    private var pageHeader: some View {
        #if os(macOS)
        HStack(spacing: 10) {
            switch target {
            case .smart(let smart):
                Image(systemName: smart.symbol).foregroundStyle(smart.tintColor)
            case .node:
                Image(systemName: node?.kind.symbol ?? "folder").foregroundStyle(.secondary)
            case .tag:
                Image(systemName: "tag").foregroundStyle(.secondary)
            case .trash:
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            Group {
                if let node, node.kind == .area || node.kind == .project {
                    Text(title)
                        .onTapGesture(count: 2) { renameRequest = SidebarListRequest(renaming: node) }
                        .help("双击重命名" + node.kind.title)
                        .accessibilityAction(named: Text("重命名")) { renameRequest = SidebarListRequest(renaming: node) }
                } else {
                    Text(title)
                }
            }
            .fontWeight(.bold)
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            if target != .trash { archiveButton.font(.callout).fixedSize() }
            if target == .trash && items.contains(where: \.isInTrash) {
                Button("清空回收站…", role: .destructive) { trashRemoval = .all }
                    .font(.callout)
            }
        }
        .font(.system(size: 23))
        .padding(.horizontal, 26)
        .padding(.top, 24)
        .padding(.bottom, 18)
        #endif
    }

    private var archiveButton: some View {
        Button("隐藏已完成ToDo") {
            do {
                let count = try ItemActions.archiveCompleted(context: context)
                showTaskNotice("已隐藏 \(count) 个已完成条目，可在「已完成」中查看。")
            } catch {
                showTaskNotice("隐藏失败：\(error.localizedDescription)")
            }
        }
        .disabled(!items.contains(where: \.isPendingArchive))
        .accessibilityIdentifier("archiveCompleted")
        .help("隐藏所有列表中已勾选的条目，仍可在「已完成」中查看")
    }

    private var isCrossList: Bool {
        switch target {
        case .smart, .tag: return true
        default: return false
        }
    }

    private func isCollapsed(_ id: UUID) -> Bool {
        if target == .smart(.logbook) { return collapsedArchive.contains(id) }
        return usesFilteredTree ? !expandedResults.contains(id) : collapsed.contains(id)
    }

    private func toggleCollapse(_ id: UUID) {
        if target == .smart(.logbook) {
            if !collapsedArchive.insert(id).inserted { collapsedArchive.remove(id) }
        } else if usesFilteredTree {
            if !expandedResults.insert(id).inserted { expandedResults.remove(id) }
        } else if !collapsed.insert(id).inserted {
            collapsed.remove(id)
        }
    }

    private func startSearch() {
        isSearching = true
        requestedAnchor = .search
        scrollRequest += 1
    }

    private func closeSearch() {
        searchFocused = false
        searchText = ""
        isSearching = false
    }

    private func startDraft() {
        guard canCreate else { return }
        presentDraft(at: ComposerLocation(list: target))
    }

    @ViewBuilder private func childDraftAction(for item: Item) -> some View {
        if canCreate && item.kind.canContainChildren && item.isOpen {
            let location = ComposerLocation(list: target, parentID: item.id)
            let allowed = ItemActions.canAdd(.todo, under: item)
            Button(allowed ? (drafts[location] == nil ? "新建子待办" : "继续子待办草稿") : "新建子待办（最多 5 层）") {
                presentDraft(at: location)
            }
            .disabled(!allowed)
        }
    }

    private var resumableDrafts: [ComposerLocation] {
        drafts.compactMap { location, draft in
            location.list == target && draft != Draft(target: target) ? location : nil
        }.sorted { draftLabel(for: $0) < draftLabel(for: $1) }
    }

    private func draftLabel(for location: ComposerLocation) -> String {
        let title = drafts[location]?.trimmedTitle ?? ""
        if let id = location.parentID, let parent = items.first(where: { $0.id == id }) {
            return parent.title + " › " + (title.isEmpty ? "子待办" : title)
        }
        return title.isEmpty ? "新建待办" : title
    }

    private func presentDraft(at location: ComposerLocation) {
        if let previous = activeLocations[target], previous != location,
           drafts[previous] == Draft(target: target) {
            drafts.removeValue(forKey: previous)
        }
        if drafts[location] == nil { drafts[location] = Draft(target: location.list) }
        activeLocations[target] = location
        searchFocused = false
        #if os(macOS)
        selectedItemID = nil
        requestedAnchor = .draft
        scrollRequest += 1
        #else
        sheet = location
        #endif
    }

    private func cancelDraft(for destination: ComposerLocation) {
        draftTitleFocused = false
        drafts.removeValue(forKey: destination)
        if activeLocations[destination.list] == destination {
            activeLocations.removeValue(forKey: destination.list)
        }
        sheet = nil
    }

    private func commitDraft(for destination: ComposerLocation) {
        guard var draft = drafts[destination], !draft.trimmedTitle.isEmpty else { return }
        do {
            let item = try draft.save(in: destination.list, under: destination.parentID, items: items, allTags: allTags, context: context)
            if let parent = item.parent {
                collapsed.remove(parent.id)
                expandedResults.insert(parent.id)
            }
            #if os(macOS)
            selectedItemID = item.id
            #endif
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        cancelDraft(for: destination)
        if isSearching { closeSearch() }
    }
}

/// Matched items keep their original section. Expanding a matching parent moves its
/// matching descendants underneath it and also reveals children outside the filter.
enum FilteredOutline {
    static func sections(_ source: [RowSection], expanded: Set<UUID>) -> [RowSection] {
        var membership: [UUID: String] = [:]
        for section in source {
            for row in section.rows { membership[row.id] = section.id }
        }

        return source.map { section in
            var rows: [FlatRow] = []
            var seen = Set<UUID>()
            func append(_ item: Item, depth: Int) {
                guard seen.insert(item.id).inserted else { return }
                let children = item.activeChildren.filter { (membership[$0.id] ?? section.id) == section.id }
                rows.append(FlatRow(id: item.id, item: item, depth: depth, hasChildren: !children.isEmpty))
                if expanded.contains(item.id) {
                    for child in children { append(child, depth: depth + 1) }
                }
            }

            for match in section.rows {
                var parent = match.item.parent
                var ancestors = Set<UUID>()
                while let ancestor = parent, expanded.contains(ancestor.id),
                      ancestors.insert(ancestor.id).inserted {
                    if membership[ancestor.id] != nil { break }
                    parent = ancestor.parent
                }
                if let parent, expanded.contains(parent.id), membership[parent.id] == section.id { continue }
                append(match.item, depth: 0)
            }
            return RowSection(id: section.id, title: section.title, rows: rows)
        }
    }
}
