# CI-Fix6 搜索导航与应用扫描优化修订记录

本次继续基于用户提供的 `FilterKit-0.0.9-CI-Fix6.zip` 及上一轮修订源码修改。应用版本号、开发版本号、DEB 版本字段均未变更。

## 1. 搜索详情页偏移：根因与修复

对照 `FilterKit-P2-45-R5.39.14/Sources/Features/Apps/AppsView.swift`：P2-45 将 `searchText` 保持在页面本地，由 `visibleApps` 对已加载的 `apps` 快照做纯内存过滤；搜索输入不会写回扫描 Store，也不会重新发布整个应用库存。

此前 0.0.9 的 `ApplicationsViewModel.searchText` 在每次输入变化时执行：

1. 创建 `Task`；
2. 调用 `FilterKitStore.setApplicationSearchText`；
3. 再调用 `currentApplicationState`；
4. 将 `state.visibleApplications` 重新赋值给 ViewModel 的 `applications`。

这会在搜索过程中反复替换 `List` 的数据源。用户从搜索结果 push 详情页时，父列表仍持续因异步状态回写而更新，可能触发 SwiftUI 导航栈/列表布局重新计算，导致搜索入口详情页偏移；普通列表直接进入没有搜索输入状态，因此不易触发。

本次修复：

- 搜索文本只保留在 `ApplicationsViewModel` 本地；
- 系统应用显示开关也只影响本地展示，不触发 Store 往返；
- `applications` 始终保持完整、稳定的扫描快照；
- 列表使用 `visibleApplications` 纯计算过滤；
- 搜索与普通列表仍使用同一个 `NavigationLink` 和 `ApplicationDetailView`，没有复制详情页或新增 NavigationStack；
- 详情页原有布局不做新的位置调整，撤销“把按钮固定到底部即可解决搜索偏移”的错误判断。

## 2. 应用扫描流程与性能

与 P2-45 对照后，确认两版都使用单一 LaunchServices 主入口：`LSApplicationWorkspace.defaultWorkspace()` + `allInstalledApplications()`；都以 `applicationIdentifier` 和 `bundleURL` 为必需字段；可选元数据缺失时最多读取一次该 APP 的 `Info.plist`。

本次不增加扫描器、不增加目录遍历、不增加备用扫描 API，也不增加每个 APP 的额外文件系统探测。

优化点：

- 缓存层负责一次去重、排序，形成规范库存顺序；
- 新增 `filterPreservingInventoryOrder`，搜索和系统应用过滤只执行线性内存筛选，不再每次搜索重新排序；
- ViewModel 不再在每次按键时通过 actor 读取并重新发布整个应用状态；
- 保留 ApplicationCache single-flight、热缓存和 LaunchServices 扫描接口；
- 保留原有图标异步加载机制，不将图标加载误算为 LaunchServices 扫描步骤。

成熟接口选择：继续使用当前项目已经接入并与 P2-45 相同的 LaunchServices Workspace 枚举入口，不引入新的私有 API 或重复扫描路径。该接口本身属于 Apple 私有 API，仍需在目标 iOS/越狱环境做运行验证。

## 3. 代码范围

- `Sources/FilterKitPresentation/Applications/ApplicationsView.swift`
- `Sources/FilterKitCore/Domain/Applications/ApplicationDescriptor.swift`
- `Sources/FilterKitSharedState/State/ApplicationState.swift`
- `Tests/FilterKitApplicationTests/ApplicationInventoryQueryTests.swift`

没有修改注入流程、特权执行后端、包管理器或版本号。

## 4. 验证结果

- Swift Debug 测试：66 项通过，0 失败。
- Swift Release 构建：待本次打包前执行。
- Linux Swift 6.2.1 测试不等于 iOS SwiftUI 导航运行时验证。
- 搜索详情页偏移仍需在设备上从“输入搜索词 -> 点击搜索结果 -> 详情页”复测。
- 没有声称真实注入后端已经打通；本次只修复搜索/列表状态更新和扫描热路径。

## 5. 既有警告

`RuntimePathProviders.swift` 的 `nonisolated(unsafe)` 对当前 Swift 6.2.1 的 `FileManager: Sendable` 常量属于冗余标注。与本次搜索和扫描问题无关，暂不扩大修改范围。
