# FilterKit 0.0.20 正式版

基于 0.0.18 正式版，完成 DPKG 与 FilterKit Native 双归属识别重构。六层架构、已验证的 Native 文件部署执行链、Rootless/roothide 在线 Theos 构建流程均保持不变。

## 本轮核心变化

- 删除安装入口来源（Applications 手动选择 / 插件源下载）作为持久化依据；安装服务不再接收或记录 source。
- 删除旧 DPKG 安装回执缓存作为归属依据。DPKG 归属只从当前越狱环境的 `var/lib/dpkg/status` 与 `var/lib/dpkg/info/*.list` 实时解析，`dpkg-query -S` 作为路径布局兼容回退。
- 按 Choicy 的模型建立 Package ↔ 文件路径映射：`Package`、可选 `Name`、`Version` 来自 status；具体 dylib/plist 路径来自对应 `.list`。
- Rootless / roothide 的 DPKG 数据库路径由动态 jbroot 转换解析，不硬编码 `/var/jb` 或 `.jbroot-*`。
- FilterKit Native 只依据写入并重新读取验证的 Native 安装回执，以及插件 dylib/plist 的精确路径匹配确认归属。
- Applications 与 Plugins 共用同一份 PluginInventoryService 识别结果；应用级关联服务也改用同一 Native 回执判定，不再读取旧 managed-plugins 镜像。
- 安装回执删除 `source`、`inputKind`、`informationStatus`、`recordState` 等入口/输入/完整性字段。插件信息完整性仍作为扫描结果的独立属性，不参与管理归属判断。
- 旧版 DPKG 回执在读取时被忽略；旧 Native 回执中额外的历史字段不参与判断。旧 `managed-plugins.json` 不再读取或写入。
- DEB 一律交给 DPKG。通过 `dpkg-deb --info`、`--contents` 和完整 control stanza 检查封包结构及 `Package`、`Version`、`Architecture`；可选 `Name` 一并保存。DEB 合法但不包含插件组件，仍由 DPKG 安装，不会改走 Native。
- DPKG 卸载按软件包身份执行，并要求当前 DPKG status 数据库仍能确认该包；Native 卸载只接受匹配的 Native 回执。

## 归属规则

| 当前文件状态 | 管理归属 |
|---|---|
| DPKG status + `.list` 确认文件属于已登记软件包 | DPKG |
| DPKG 查询确认文件归属 | DPKG |
| 无 DPKG 文件归属，且存在完整、路径匹配的 Native 回执 | FilterKit Native |
| 两者均无法证明 | 外部 / 未知 |

插件信息完整性（dylib、plist、Filter 配置）与管理归属完全独立。文件信息完整不代表由 FilterKit 安装；手动选择入口也不再决定归属。

## DEB 与插件组件

DEB 封包完整性和插件组件完整性是两个独立问题。合法 DEB 即使没有 dylib/plist，仍然交给 DPKG；安装后是否出现在插件清单，取决于 ElleKit 活动目录实际发现的插件文件。

## 构建

GitHub Actions 保留两个独立构建任务：Rootless 使用官方 Theos，roothide 使用 roothide/Theos；macOS 使用 `macos-latest`，iOS SDK 使用 Runner 当前 Xcode 提供的 SDK，不固定具体版本。最终 Mach-O 使用 ldid 签名后再由 Theos 打包 DEB。Rootful 不在支持范围内。

## 验证边界

本轮仅修改既有测试以适配新的权威模型，没有新增测试专用生产代码。现有 50 项 Swift Package 测试全部通过。当前执行环境不能替代 GitHub macOS Runner 的 Xcode/双 Theos 在线构建，也不能替代 Dopamine Rootless/roothide 真机验证。0.0.18 已在设备完成的 DYYY Native 文件部署链没有改动，但 0.0.19 的归属识别仍需在设备上用 DPKG 安装插件与 Native 手动部署插件分别验收。


## 0.0.20：Choicy 式双源扫描与软件包级插件归并

- 扫描流程分为实际注入目录文件发现、DPKG status + info/*.list 归属解析、Native 回执核对和统一归并。
- 新增 `PluginInventoryGroup`：同一个 DPKG Package 只生成一个父级实体，其 dylib/plist 插件组件作为子项；Native 与 External/Unknown 仍按独立插件显示。
- Dylib 与 plist 若分别被不同 DPKG 包拥有，归属判定为冲突未知，不猜测、不赋予任一包管理权。
- 文件扫描仅发现组件，不授予 FilterKit 管理权；DPKG 归属优先于过期 Native 回执。
- DPKG 卸载仍按 Package Identifier 执行，详情确认明确提示卸载整个包，避免单独删除某个组件。
- 插件列表与详情移除注入信息完整性、文件归属、物理文件名/路径、文件大小和修改时间等诊断信息；保留名称、版本、作者、软件包信息及应用关联功能。
- 现有 50 项测试基础上新增软件包归并测试；测试结果见本轮构建记录。

本轮不改变六层架构、Native 部署链、应用关联模型或安装入口规则。当前环境可运行 Swift Package 回归测试，但不能替代 GitHub macOS Xcode/双 Theos 在线构建及 Dopamine Rootless/roothide 真机验收。
