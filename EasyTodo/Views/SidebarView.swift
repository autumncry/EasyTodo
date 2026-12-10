import SwiftUI
import SwiftData

struct SidebarView: View {
    @Binding var target: NavTarget?
    let items: [Item]
    let tags: [Tag]
    var opensListsAsLinks = false
    @EnvironmentObject private var sync: LANSyncEngine
    @Environment(\.modelContext) private var context
    @State private var collapsedAreas = Set<UUID>()
    @State private var listEditor: SidebarListRequest?
    @State private var errorMessage: String?
    #if os(macOS)
    @State private var draggedID: UUID?
    #endif

    private var organization: SidebarOrganization {
        SidebarOrganization(items: items.filter(\.isVisibleInActiveLists))
    }

    var body: some View {
        List(selection: opensListsAsLinks ? nil : $target) {
            row(.inbox)
            Section {
                ForEach([SmartList.today, .upcoming, .anytime, .someday]) { list in row(list) }
            }
            Section {
                row(.logbook)
                row(.flagged)
            }

            if !organization.children(of: nil).isEmpty {
                Section {
                    #if os(macOS)
                    organizationHeader
                        .selectionDisabled()
                        .listRowInsets(EdgeInsets(top: 1, leading: 3, bottom: 1, trailing: 3))
                    #endif
                    organizationRows
                } header: {
                    #if os(iOS)
                    Text("项目与区域")
                    #endif
                }
            }

            if !tags.isEmpty {
                Section("标签") {
                    ForEach(TaskTags.unique(tags.map(\.name)), id: \.self) { name in
                        entry(.tag(name)) { Label(name, systemImage: "number") }
                    }
                }
            }

            Section {
                entry(.trash) { Label("回收站", systemImage: "trash") }
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label("局域网同步", systemImage: sync.peerCount > 0 ? "wifi" : "wifi.slash")
                    Text(sync.statusText).font(.caption2).lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
        }
        .listStyle(.sidebar)
        .sheet(item: $listEditor) { request in
            SidebarListForm(request: request, items: items) { target = .node($0.id) }
        }
        .onChange(of: selectedPath) {
            if let area = selectedPath.last { collapsedAreas.remove(area) }
        }
        .alert("无法更新侧边栏", isPresented: Binding(get: { errorMessage != nil },
                                                 set: { if !$0 { errorMessage = nil } })) {
            Button("好") {}
        } message: { Text(errorMessage ?? "") }
    }

    private var selectedPath: [UUID] {
        guard case .node(let id) = target, let item = items.first(where: { $0.id == id }),
              let area = organization.area(of: item) else { return [] }
        return [item.id, area.id]
    }

    @ViewBuilder
    private func entry<Content: View>(_ destination: NavTarget, @ViewBuilder label: () -> Content) -> some View {
        if opensListsAsLinks {
            NavigationLink(value: destination, label: label)
        } else {
            label().tag(destination)
        }
    }

    private func row(_ list: SmartList) -> some View {
        let count = SmartListQuery.badgeCount(for: list, in: items)
        return entry(.smart(list)) {
            HStack {
                Label {
                    Text(list.title)
                } icon: {
                    Image(systemName: list.symbol).foregroundStyle(list.tintColor)
                }
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    #if os(macOS)
    private var organizationHeader: some View {
        HStack {
            Text("项目与区域").font(.caption.weight(.semibold))
            Spacer()
            Label("顶层", systemImage: "tray")
                .font(.caption2)
                .accessibilityLabel("移至顶层的拖放位置")
        }
        .padding(.horizontal, 7)
        .foregroundStyle(.secondary)
        .help("将项目拖到这里可移出区域")
        .accessibilityIdentifier("sidebar-root-drop")
        .modifier(MacSidebarDrop(target: .container(nil), height: 24,
                                 organization: organization, sourceID: $draggedID, move: move))
    }
    #endif

    @ViewBuilder private var organizationRows: some View {
        ForEach(organization.children(of: nil), id: \.id) { root in
            nodeRow(root, nested: false)
            if root.kind == .area && !collapsedAreas.contains(root.id) {
                let projects = organization.children(of: root)
                ForEach(projects, id: \.id) { nodeRow($0, nested: true) }
                if projects.isEmpty {
                    let empty = HStack {
                        Text("暂无项目").font(.caption).foregroundStyle(.tertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 33)
                    #if os(macOS)
                    empty
                        .help("将项目拖到这里即可加入此区域")
                        .modifier(MacSidebarDrop(target: .container(root.id), height: 22,
                                                 organization: organization, sourceID: $draggedID, move: move))
                        .listRowInsets(EdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3))
                        .selectionDisabled()
                    #else
                    empty
                    #endif
                }
            }
        }
    }

    @ViewBuilder private func nodeRow(_ item: Item, nested: Bool) -> some View {
        #if os(macOS)
        HStack(spacing: 3) {
            Button { target = .node(item.id) } label: {
                nodeLabel(item, nested: nested)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar-node-" + item.id.uuidString)
            if item.kind == .area { disclosure(item) }
        }
        .padding(.horizontal, 6)
        .background(target == .node(item.id) ? Color.accentColor.opacity(0.17) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contextMenu { nodeActions(item) }
        .modifier(MacSidebarDrop(target: .item(item), height: 28,
                                 organization: organization, sourceID: $draggedID, move: move))
        .listRowInsets(EdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3))
        .tag(NavTarget.node(item.id))
        #else
        HStack {
            entry(.node(item.id)) { nodeLabel(item, nested: nested) }
            if item.kind == .area { disclosure(item) }
        }
        .tag(NavTarget.node(item.id))
        .contextMenu { nodeActions(item) }
        #endif
    }

    private func nodeLabel(_ item: Item, nested: Bool) -> some View {
        HStack(spacing: 7) {
            if nested {
                Rectangle().fill(.quaternary).frame(width: 1, height: 16).padding(.leading, 9)
            }
            Image(systemName: item.kind == .area ? "square.stack.3d.up" : "folder")
                .foregroundStyle(.secondary)
                .frame(width: 17)
            Text(item.title).lineLimit(1)
                .fontWeight(item.kind == .area ? .medium : .regular)
            Spacer(minLength: 2)
            if item.isSidebarPinned {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityLabel("已置顶")
            }
            if item.kind == .project, !item.activeChildren.isEmpty {
                Text("\(item.activeChildren.filter(\.isCompleted).count)/\(item.activeChildren.count)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func disclosure(_ area: Item) -> some View {
        Button {
            if !collapsedAreas.insert(area.id).inserted { collapsedAreas.remove(area.id) }
        } label: {
            Image(systemName: collapsedAreas.contains(area.id) ? "chevron.right" : "chevron.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                #if os(macOS)
                .frame(width: 32, height: 28)
                #else
                .frame(width: 44, height: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel((collapsedAreas.contains(area.id) ? "展开" : "折叠") + area.title)
    }

    @ViewBuilder private func nodeActions(_ item: Item) -> some View {
        Button("重命名" + item.kind.title + "…") { listEditor = SidebarListRequest(renaming: item) }
        Divider()
        Button(item.isSidebarPinned ? "取消置顶" : "在同级置顶") {
            do { try organization.togglePin(item, context: context) }
            catch { errorMessage = error.localizedDescription }
        }
        let up = organization.adjacent(to: item, direction: -1)
        let down = organization.adjacent(to: item, direction: 1)
        Button("上移") { if let up { _ = move(item, to: up) } }.disabled(up == nil)
        Button("下移") { if let down { _ = move(item, to: down) } }.disabled(down == nil)
        Divider()
        if item.kind == .area {
            Button("在此区域新建项目…") { listEditor = SidebarListRequest(kind: .project, areaID: item.id) }
        } else {
            Menu("移到") {
                Button("顶层（独立项目）") { _ = move(item, to: .endOf(nil)) }
                    .disabled(item.parent == nil)
                ForEach(organization.children(of: nil).filter { $0.kind == .area }, id: \.id) { area in
                    Button(area.title) { _ = move(item, to: .endOf(area.id)) }
                        .disabled(item.parent?.id == area.id)
                }
            }
        }
    }

    private func move(_ item: Item, to destination: SidebarOrganization.Destination) -> Bool {
        do {
            let result = try organization.move(item, to: destination, context: context)
            if result, let area = organization.area(of: item) { collapsedAreas.remove(area.id) }
            return result
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

struct SidebarListRequest: Identifiable {
    let id = UUID()
    let kind: ItemKind
    let areaID: UUID?
    let renameID: UUID?
    let initialName: String

    init(kind: ItemKind, areaID: UUID? = nil) {
        self.kind = kind
        self.areaID = areaID
        renameID = nil
        initialName = ""
    }

    init(renaming item: Item) {
        kind = item.kind
        areaID = nil
        renameID = item.id
        initialName = item.title
    }
}

struct SidebarListForm: View {
    let request: SidebarListRequest
    let items: [Item]
    let onCreate: (Item) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(request: SidebarListRequest, items: [Item], onCreate: @escaping (Item) -> Void = { _ in }) {
        self.request = request
        self.items = items
        self.onCreate = onCreate
        _name = State(initialValue: request.initialName)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text((request.renameID == nil ? "新建" : "重命名") + request.kind.title).font(.headline)
            if let id = request.areaID, let area = items.first(where: { $0.id == id }) {
                Label(area.title, systemImage: "square.stack.3d.up").font(.callout).foregroundStyle(.secondary)
            }
            TextField(request.kind.title + "名称", text: $name).focused($nameFocused).onSubmit(save)
                .accessibilityIdentifier("sidebarListName")
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.renameID == nil ? "创建" : "保存", action: save).keyboardShortcut(.defaultAction).disabled(trimmedName.isEmpty)
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 315)
        #else
        .presentationDetents([.height(230)])
        #endif
        .onAppear { nameFocused = true }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let id = request.renameID {
            do {
                guard let item = items.first(where: { $0.id == id }) else {
                    throw SidebarOrganization.RenameError.unavailable
                }
                try SidebarOrganization.rename(item, to: trimmedName, context: context)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        let area = request.areaID.flatMap { id in items.first { $0.id == id && $0.isVisibleInActiveLists && $0.kind == .area } }
        guard request.areaID == nil || area != nil else {
            errorMessage = "此区域已不可用。"
            return
        }
        let siblings = SidebarOrganization(items: items).children(of: area)
        let item = Item(title: trimmedName, kind: request.kind, parent: area)
        item.sortIndex = (siblings.last(where: { !$0.isSidebarPinned })?.sortIndex ?? 0) + 1024
        context.insert(item)
        do { try context.save() }
        catch {
            context.delete(item)
            errorMessage = error.localizedDescription
            return
        }
        onCreate(item)
        dismiss()
    }
}

#if os(macOS)
struct SidebarFooter: View {
    @Binding var target: NavTarget?
    let canShowDetails: Bool
    @Binding var showSidebar: Bool
    @Binding var showDetail: Bool
    var items: [Item] = []
    @State private var listEditor: SidebarListRequest?

    private var selectedArea: Item? {
        guard case .node(let id) = target else { return nil }
        return items.first { $0.id == id && $0.kind == .area && $0.isVisibleInActiveLists }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Menu {
                    if let area = selectedArea {
                        Button("在「" + area.title + "」中新建项目…") {
                            listEditor = SidebarListRequest(kind: .project, areaID: area.id)
                        }
                    }
                    Button(selectedArea == nil ? "新建项目…" : "新建独立项目…") {
                        listEditor = SidebarListRequest(kind: .project)
                    }
                    Button("新建区域…") { listEditor = SidebarListRequest(kind: .area) }
                } label: {
                    Label("新建列表", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("新建列表")
                Spacer()
                Menu {
                    Button("隐藏侧边栏") { showSidebar = false }
                        .keyboardShortcut("/", modifiers: .command)
                    Button(showDetail && canShowDetails ? "隐藏详情" : "显示详情") {
                        showDetail.toggle()
                    }
                    .disabled(!canShowDetails)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("视图选项")
                .help("视图选项")
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 19)
            .frame(height: 46)
        }
        .sheet(item: $listEditor) { request in
            SidebarListForm(request: request, items: items) { target = .node($0.id) }
        }
    }
}
#endif
