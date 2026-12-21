import SwiftUI
import SwiftData
import Accessibility

@Observable
final class TaskNotices {
    struct Message: Identifiable {
        let id = UUID()
        let text: String
    }

    private(set) var current: Message?

    @MainActor func callAsFunction(_ text: String) {
        current = Message(text: text)
        AccessibilityNotification.Announcement(text).post()
    }

    func dismiss(_ id: UUID) {
        if current?.id == id { current = nil }
    }
}

private struct TaskNoticesKey: EnvironmentKey {
    static let defaultValue = TaskNotices()
}

extension EnvironmentValues {
    var showTaskNotice: TaskNotices {
        get { self[TaskNoticesKey.self] }
        set { self[TaskNoticesKey.self] = newValue }
    }

    @Entry var completionSource: String? = nil
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Item.sortIndex)]) private var allItems: [Item]
    @Query(sort: [SortDescriptor(\Tag.name)]) private var allTags: [Tag]

    @State private var target: NavTarget? = NavTarget.smart(.today)
    @State private var selectedItemID: UUID?
    @State private var collapsed: Set<UUID> = []
    @State private var showSidebar = true
    @State private var showDetail = true
    @State private var notices = TaskNotices()
    @State private var seeded = false
    @StateObject private var sync = LANSyncEngine()

    private var selectedItem: Item? {
        guard let id = selectedItemID else { return nil }
        return allItems.first(where: { $0.id == id })
    }

    private var completionSourceLabel: String? {
        switch target {
        case .smart(let list) where list != .logbook: return list.title
        case .tag(let name): return "#" + name
        default: return nil
        }
    }

    private var viewingArchivedNode: Bool {
        guard case .node(let id) = target else { return false }
        return allItems.first(where: { $0.id == id })?.isArchived == true
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var phonePath = NavigationPath()
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            macLayout
                .handlesExternalEvents(preferring: ["easytodo://list/"], allowing: ["*"])
                .onOpenURL(perform: openWidgetLink)
                .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { notification in
                    guard let saved = notification.object as? ModelContext, saved.container === context.container else { return }
                    WidgetSnapshot.publish(from: context.container)
                }
            #else
            if sizeClass == .compact {
                phoneLayout
            } else {
                splitLayout
            }
            #endif
        }
        .environment(\.showTaskNotice, notices)
        .environment(\.completionSource, completionSourceLabel)
        .overlay(alignment: .bottom) {
            if let notice = notices.current {
                Text(notice.text)
                    .font(.callout.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
                    }
                    .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 64)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("taskNotice")
            }
        }
        .task(id: notices.current?.id) {
            guard let id = notices.current?.id else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            notices.dismiss(id)
        }
        #if os(iOS)
        .onChange(of: target) { _, _ in selectedItemID = nil }
        #endif
        .onChange(of: viewingArchivedNode) { _, isArchived in
            guard isArchived else { return }
            selectedItemID = nil
            target = .smart(.logbook)
            #if os(iOS)
            if sizeClass == .compact { phonePath = NavigationPath([NavTarget.smart(.logbook)]) }
            #endif
        }
        .onChange(of: selectedItem?.isArchived) { previous, current in
            guard let previous, let current, previous != current else { return }
            if target == .smart(.logbook) ? !current : current {
                selectedItemID = nil
                #if os(iOS)
                if sizeClass == .compact, phonePath.count > 1 { phonePath.removeLast() }
                #endif
            }
        }
        .task { bootstrap() }
    }

    private func itemList(_ destination: NavTarget, selection: Binding<UUID?>,
                          activateRow: ((UUID) -> Void)? = nil) -> some View {
        ItemListPane(target: destination, items: allItems, allTags: allTags,
                     selectedItemID: selection, collapsed: $collapsed, activateRow: activateRow)
    }

    private func details(_ item: Item, onClose: @escaping () -> Void) -> some View {
        ItemDetailView(item: item, allTags: allTags,
                       containers: allItems.filter { ($0.kind == .project || $0.kind == .area) && !$0.isInTrash && !$0.isArchived },
                       onClose: onClose)
            .id(item.id)
    }

    #if os(macOS)
    private var sidebarTarget: Binding<NavTarget?> {
        Binding(get: { target }, set: { destination in
            if target != destination { selectedItemID = nil }
            target = destination
        })
    }

    private func openWidgetLink(_ url: URL) {
        guard let destination = WidgetDestination(url: url),
              let list = SmartList(rawValue: destination.list.rawValue) else { return }
        bootstrap()
        target = .smart(list)
        selectedItemID = allItems.first { $0.id == destination.itemID && $0.isOpen &&
            ($0.kind == .todo || $0.kind == .checklist) }?.id
        if selectedItemID != nil { showDetail = true }
    }

    // Reserve a fixed band outside each scroll view. Only backgrounds and dividers
    // extend behind the native window controls.
    private static let windowDragHeight: CGFloat = 38
    @Environment(\.displayScale) private var displayScale

    private var columnDivider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1 / displayScale)
            .accessibilityHidden(true)
    }

    private var macLayout: some View {
        GeometryReader { geometry in
            macColumns(overlaysDetail: geometry.size.width < (showSidebar ? 800 : 610))
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 520, minHeight: 340)
    }

    private func macColumns(overlaysDetail: Bool) -> some View {
        HStack(spacing: 0) {
            if showSidebar {
                VStack(spacing: 0) {
                    SidebarView(target: sidebarTarget, items: allItems, tags: allTags)
                        .environmentObject(sync)
                        .scrollContentBackground(.hidden)
                        .clipped()
                    SidebarFooter(target: sidebarTarget, canShowDetails: selectedItem != nil,
                                  showSidebar: $showSidebar, showDetail: $showDetail, items: allItems)
                }
                .padding(.top, Self.windowDragHeight)
                .frame(width: 230)
                .background(.regularMaterial)
            } else {
                VStack {
                    Spacer()
                    Button { showSidebar = true } label: {
                        Image(systemName: "sidebar.left").frame(width: 30, height: 42)
                    }
                    .buttonStyle(.plain)
                    .help("显示侧边栏 (⌘/)")
                    .accessibilityLabel("显示侧边栏")
                    .keyboardShortcut("/", modifiers: .command)
                }
            }
            columnDivider
            itemList(target ?? .smart(.today), selection: Binding(get: { selectedItemID }, set: { id in
                selectedItemID = id
                if id != nil { showDetail = true }
            }), activateRow: { id in
                let wasOpen = selectedItemID == id && showDetail
                selectedItemID = id
                showDetail = !wasOpen
            })
                .padding(.top, Self.windowDragHeight)
                .frame(minWidth: 285, maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    if overlaysDetail, showDetail, let item = selectedItem {
                        details(item) { showDetail = false }
                            .padding(.top, Self.windowDragHeight)
                            .frame(maxWidth: 300, maxHeight: .infinity)
                            .background(.background)
                            .overlay(alignment: .leading) { columnDivider }
                    }
                }
            if !overlaysDetail, showDetail, let item = selectedItem {
                columnDivider
                details(item) { showDetail = false }
                    .padding(.top, Self.windowDragHeight)
                    .frame(minWidth: 245, idealWidth: 290, maxWidth: 330)
            }
        }
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: Self.windowDragHeight)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .accessibilityHidden(true)
        }
    }
    #else
    private var phoneLayout: some View {
        NavigationStack(path: $phonePath) {
            SidebarView(target: $target, items: allItems, tags: allTags, opensListsAsLinks: true)
                .environmentObject(sync)
                .navigationTitle("列表")
                .navigationDestination(for: NavTarget.self) { destination in
                    itemList(destination, selection: Binding(get: { selectedItemID }, set: { id in
                        guard let id, selectedItemID != id else { return }
                        selectedItemID = id
                        phonePath.append(id)
                    }))
                    .onAppear {
                        target = destination
                        selectedItemID = nil
                    }
                }
                .navigationDestination(for: UUID.self) { id in
                    if let item = allItems.first(where: { $0.id == id }) {
                        details(item) { if !phonePath.isEmpty { phonePath.removeLast() } }
                    }
                }
        }
    }

    private var splitLayout: some View {
        NavigationSplitView {
            SidebarView(target: $target, items: allItems, tags: allTags)
                .environmentObject(sync)
                .navigationTitle("列表")
        } content: {
            itemList(target ?? .smart(.today), selection: $selectedItemID)
        } detail: {
            if let item = selectedItem {
                details(item) { selectedItemID = nil }
            } else {
                ContentUnavailableView("点击条目查看详情", systemImage: "sidebar.trailing")
            }
        }
    }
    #endif

    // MARK: - Bootstrap
    private func bootstrap() {
        guard !seeded else { return }
        seeded = true
        SeedLoader.importIfNeeded(context: context)
        #if os(macOS)
        WidgetSnapshot.publish(from: context.container)
        #endif
        configureSync()
        applyLaunchPresets()
        #if os(iOS)
        if sizeClass == .compact {
            phonePath.append(target ?? .smart(.today))
        }
        #endif
    }

    private func applyLaunchPresets() {
        let defaults = UserDefaults.standard
        if let preset = defaults.string(forKey: "presetTarget") {
            switch preset {
            case "today": target = .smart(.today)
            case "inbox": target = .smart(.inbox)
            case "flagged": target = .smart(.flagged)
            case "logbook", "completed": target = .smart(.logbook)
            case "trash": target = .trash
            default:
                if let id = UUID(uuidString: preset) { target = .node(id) }
            }
        }
        if defaults.bool(forKey: "presetSelectFirst") {
            let list = SmartListQuery.items(for: .today, in: allItems)
            if let first = list.first { selectedItemID = first.id }
        }
        if defaults.bool(forKey: "presetHideSidebar") { showSidebar = false }
        if defaults.bool(forKey: "presetHideDetail") { showDetail = false }
    }

    private func configureSync() {
        sync.snapshotProvider = { [context] in
            do {
                if context.hasChanges { try context.save() }
                return SnapshotCodec.encode(try SnapshotCodec.make(context: context))
            } catch {
                NSLog("EasyTodo: cannot read local changes for sync: %@", error.localizedDescription)
                return nil
            }
        }
        sync.snapshotHandler = { [context] data in
            guard let snapshot = SnapshotCodec.decode(data) else { return }
            do {
                if context.hasChanges { try context.save() }
            } catch {
                NSLog("EasyTodo: cannot save edits before merging: %@", error.localizedDescription)
                return
            }
            let merged = SnapshotMerger.apply(snapshot, context: ModelContext(context.container))
            if merged > 0 {
                NSLog("EasyTodo sync: merged %d items from %@", merged, snapshot.deviceName)
            }
        }
        sync.start()
    }
}
