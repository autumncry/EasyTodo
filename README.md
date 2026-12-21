# EasyTodo

EasyTodo 是用于 macOS 和 iPhone 的原生待办应用。任务保存在本机，可通过局域网在设备之间同步。

## Mac 下载与安装

[下载 EasyTodo v0.1 安装包](https://github.com/autumncry/EasyTodo/releases/download/v0.1/EasyTodo-v0.1-macOS.dmg)。支持 macOS 15 或更新版本，适用于 Apple 芯片和 Intel Mac。打开 DMG，将 **EasyTodo.app** 拖入 **Applications（应用程序）**，再从「应用程序」启动。

**首次启动提示「无法验证开发者」时**，请先确认安装包来自官方发布页并核对 SHA-256。v0.1 使用临时签名（ad hoc），未经 Apple 公证。确认来源后，可在「终端」逐行执行以下命令。[官方发布页与校验值](https://github.com/autumncry/EasyTodo/releases/tag/v0.1)

```sh
xattr -dr com.apple.quarantine "/Applications/EasyTodo.app"
open "/Applications/EasyTodo.app"
```

第一行只移除 EasyTodo 的下载隔离标记，第二行启动应用。也可以先尝试打开一次，再在「系统设置 → 隐私与安全性」选择「仍要打开」。如需局域网同步，请在系统单独询问本地网络权限时选择「允许」。[完整安装说明](docs/安装说明.txt) · [Apple 首次打开应用指南](https://support.apple.com/zh-cn/102445)

## Mac 桌面小组件（开发版）

首次打开带小组件的 EasyTodo 后，右键点桌面空白处，选择「编辑小组件」，搜索 EasyTodo，选择小、中或大号。默认显示「今天」的未完成待办，包括过期和今晚的任务。右键点小组件，选择「编辑小组件」，可单独切换到「收件箱」或「已加旗帜」。

点标题打开完整列表，点某一行打开任务详情。主应用在保存或接收同步后更新本机共享摘要，由 macOS 安排刷新。GitHub 上的 v0.1 安装包发布早于此功能。

## 列表与层级

区域用来组织项目。项目可以独立出现在侧栏，也可以归入一个区域。任务树支持五级：项目中的主任务是第 1 级，每个标题、任务或检查项再向下占一级。区域和项目作为容器，不计入这五级。既有较深的任务树仍能读取，也可以向上整理。

主任务用方框和半粗体标题，子任务用蓝色空心圆和细分隔线。再往下的层级使用相同字号和圆圈大小，通过少量缩进和不同色环区分。点标记切换完成状态。Mac 上双击父项标题展开或折叠子项，单击标题查看详情，再点同一行收起详情。iPhone 可点行尾箭头展开子项，点标题进入详情。按住标记旁的拖动区域，把条目拖到同级条目的上沿或下沿即可排序，移动父项会带上整棵子树。要改变归属，可使用移动、缩进或取消缩进。Mac 侧栏支持拖动区域和项目，以及在同级置顶。右键（iPhone 上长按）侧栏的项目或区域，选择「重命名」即可修改名称；Mac 也可双击内容区的项目或区域标题。

## 新建、完成和回收站

- Mac 在列表底部点加号或按 ⌘N，录入后按回车保存。iPhone 使用右下角的加号。从项目、日程或标签页新建会保留对应的归属或属性。
- 勾选父项会一并完成仍开放的子项。完成项先以删除线留在原列表，右上角「隐藏已完成ToDo」会把它们收进「已完成」，保留层级和来源。
- 反勾可以取消完成。撤销一次父项的批量完成时，先前独立完成的子项保持原状态。
- 回收站支持恢复、彻底删除与清空。彻底删除会保留用于设备同步的标识，避免离线设备的旧快照重新创建条目。

## 日期与标签

点日历图标可直接选某年某月的日期，也可用「今天」「今晚」「某天」快捷项。提醒时分随开始日期保存；截止日期可独立设置。日期、提醒时间和截止日期都会随任务同步。当前版本不发送系统通知。

点标签图标可连续选择或移除「日常」「家庭」「办公」「重要」「待定」及已有标签。输入新名称后按回车或点「创建」可添加自定义标签。草稿保存后才将所选标签写入任务。

## 构建和测试

使用 Xcode 打开 `EasyTodo.xcodeproj`，选择 `EasyTodo` scheme 和 Mac 或 iPhone 模拟器。部署目标为 macOS 15 和 iOS 18。工程已提交；修改 `project.yml` 后可用 XcodeGen 的 `xcodegen generate` 重新生成。

Mac 小组件需要主应用与扩展使用同一团队签名。在 Xcode 中为两个 target 选择相同团队，或在 `Config/LocalSigning.xcconfig` 中设置 `DEVELOPMENT_TEAM`。共享容器使用团队标识前缀，原有 SwiftData 数据库仍由主应用管理。

```sh
xcodebuild -project EasyTodo.xcodeproj -scheme EasyTodo \
  -configuration Debug -destination 'platform=macOS' build

xcodebuild -project EasyTodo.xcodeproj -scheme EasyTodo \
  -configuration Debug -destination 'generic/platform=iOS Simulator' build

Tests/run-regressions.sh
```

在自己的 iPhone 上运行时，请在 Xcode 中选择自己的开发团队和可签名的 Bundle Identifier。团队设置也可写入本机的 `Config/LocalSigning.xcconfig`。真机签名配置由使用者自行管理。

## 数据与同步

两端使用 SwiftUI 和 SwiftData。局域网同步使用 MultipeerConnectivity，首次使用需允许本地网络访问。应用会自动连接附近运行 EasyTodo 的设备，并交换全量任务快照，按 UUID 和修改时间合并。当前版本没有用户配对验证，请仅在可信网络中使用。CloudKit 默认关闭。

新数据库首次打开时导入原创示例「周末出行」，来自 `EasyTodo/Resources/seed.json`。已有数据库继续使用自己的任务和层级。开发期间使用过其他欢迎示例的设备，可在本地的 `EasyTodo/Resources/MigrationTemplates/` 保留原迁移模板 `legacy-seed.json`，供识别旧副本；该文件不在版本库中。
