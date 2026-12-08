import SwiftUI
import SwiftData

/// 全局开关：CloudKit 同步是否启用。
/// 付费开发者账号 + Xcode 登录 + 创建 iCloud 容器 iCloud.com.caorunyu.easytodo 后，把这里改成 true。
enum AppConfig {
    static let useCloudKit = false
    static let cloudKitContainerID = "iCloud.com.caorunyu.easytodo"
}

@main
struct EasyTodoApp: App {
    let container: ModelContainer = EasyTodoApp.makeContainer()

    static func makeContainer() -> ModelContainer {
        let schema = Schema([Item.self, Tag.self, LegacySeedAlias.self, PurgedItem.self])
        do {
            if AppConfig.useCloudKit {
                let config = ModelConfiguration("EasyTodo",
                                                schema: schema,
                                                cloudKitDatabase: .private(AppConfig.cloudKitContainerID))
                return try ModelContainer(for: schema, configurations: [config])
            } else {
                let config = ModelConfiguration("EasyTodo", schema: schema)
                return try ModelContainer(for: schema, configurations: [config])
            }
        } catch {
            fatalError("无法创建 ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modelContainer(container)
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 910, height: 640)
        .commands { EasyTodoCommands() }
        #endif
    }
}


#if os(macOS)
struct EasyTodoListCommands {
    let canCreate: Bool
    let create: () -> Void
    let search: () -> Void
}

private struct EasyTodoListCommandsKey: FocusedValueKey {
    typealias Value = EasyTodoListCommands
}

extension FocusedValues {
    var easyTodoListCommands: EasyTodoListCommands? {
        get { self[EasyTodoListCommandsKey.self] }
        set { self[EasyTodoListCommandsKey.self] = newValue }
    }
}

private struct EasyTodoCommands: Commands {
    @FocusedValue(\.easyTodoListCommands) private var list

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建待办") { list?.create() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(list?.canCreate != true)
        }
        CommandGroup(after: .textEditing) {
            Button("查找待办") { list?.search() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(list == nil)
        }
    }
}
#endif
