# FilterKit 0.0.27 正式版

本版本以 `FilterKit-0.0.17-CI-Fix4` 原始源码为唯一基线，重新实现插件扫描、DPKG 归属识别和卸载管理，不导入 0.18～0.21 的扫描/安装记录兼容逻辑。

## 本轮核心变化

- 插件发现采用 Choicy `CHPTweakList` 方式：扫描当前 ElleKit 活动目录，以 plist 为入口，按同名 dylib 配对；不递归扫描，也不要求元数据完整才显示插件。
- DPKG 识别采用 Choicy `CHPPackageInfo` 方式：读取当前 Rootless/roothide 的 `dpkg/status` 和 `dpkg/info/*.list`，以实际 dylib 文件清单关联 Package Identifier。
- Plugins 列表按 Package Identifier 合并 DPKG 软件包：同一个包只显示一行，详情页列出该包全部插件组件；Native/非 DPKG 插件仍独立显示。
- 插件名称、版本、作者优先读取 plist；缺少时回退到 DPKG status 中的 Name、Version、Author。
- 删除 `ManagedPluginRegistry`、旧 `DPKGPackageOwnershipResolver`、Native/DPKG 安装回执模型及信息完整性状态判断，不再用安装来源或历史注入记录决定归属。
- DPKG 插件通过 `dpkg -r Package-Identifier` 按软件包卸载。
- 非 DPKG 插件进入直接文件管理路径；卸载前必须确认，确认后仅删除当前活动 ElleKit 目录中该插件配对的 dylib 和 plist。删除前再次检查 DPKG 数据库；卸载前再次检查 DPKG 数据库；只有明确命中 DPKG 包才转交 DPKG，无法识别/归属有歧义的项目显示强制删除确认。
- DPKG 插件卸载不受应用关联限制，始终通过 dpkg -r 按 Package Identifier 卸载整个包。非 DPKG 插件只有关联到已安装普通用户应用才允许扩展关联和强制卸载；仅关联系统应用、没有普通应用关联或关联信息无法读取时保持只读。
- `Filter.Bundles` 和 `Filter.Executables` 都参与普通应用关联识别。
- 插件列表优先显示独占关联应用图标；没有可用图标时显示默认插件图标。插件列表和详情继续隐藏文件大小、修改时间、注入信息完整性、文件归属诊断及内部文件名等非必要信息。

## 管理归属边界

本版本不再保存安装来源/安装回执来推断插件来源。DPKG 是由实时 `.list` 文件清单证明的；没有 DPKG 归属的插件进入 FilterKit 的直接文件操作路径。这里的“FilterKit 文件管理”表示操作路径，不宣称能够证明该文件最初由 FilterKit 安装。正因来源不能证明，直接删除始终要求用户二次确认。

## 架构与构建

保持既定六层逻辑架构、单一主工程、Rootless/roothide 双构建；不支持 Rootful，不增加 Helper 或常驻 RootDaemon。在线构建使用 macOS Runner、匹配的 Theos 发行版和 ldid 签名。


## 0.0.27 外部文件访问与特权写入修复

- 新增统一外部文件协调读取和私有暂存入口，支持文件选择器提供的外部容器 URL；后续安装流程只使用 FilterKit 私有副本。
- 统一由导入入口管理 Security Scope，避免 ZIP 处理器重复开启/关闭访问权限。
- 扩展关联修改改走 persona 99 特权文件替换、原子发布和内容验证，不再由 APP 进程直接写 TweakInject。
- 关联策略与 plist 发布增加失败恢复。
- 在线手动构建改为单一目标 job，只构建所选 Rootless 或 RootHide，不再并行生成两个 DEB。

## 0.0.26 更新
- Applications 与 Plugins 共用进程内 LaunchServices 应用清单，应用扫描结果一次性发布。
- DPKG 插件在保留 DPKG 软件包管理权的同时，可对已关联普通用户 APP 编辑扩展关联。
- ZIP 支持多个 dylib/plist 组件批量 Native 部署；合法 DEB 始终走 DPKG。
- Native 插件按唯一独占 APP 分组，组内插件仍独立管理。
- DPKG 与 Native 统一进入同一个插件详情页面，所有组件在第一页平铺；每个组件独立显示关联并管理扩展关联。
- 插件详情底部只有一个卸载按钮：DPKG 按 Package ID 整包卸载，Native 按当前列表条目批量卸载全部组件。
- Native 缺少 plist 时自动生成 ElleKit Filter 与 FilterKit 管理元数据，提供稳定 Identifier、名称、来源文件和目标 APP 信息；不伪造未知版本或作者。
- 删除 Applications 列表右上角“+”注入入口及列表页目标 APP 暂存逻辑；注入仅从明确打开的应用详情发起。
- 应用详情增加应用版本、构建版本、可执行文件、团队标识、应用类型和安装路径等信息。


## 0.0.26 ZIP 与 RootHide DEB 修复

- ZIP 插件包支持常见目录层级、README/图片/说明文件等非插件内容、Deflate Data Descriptor；只提取 dylib 和 plist，不将无关文件当作插件。
- ZIP 递归识别多个 dylib；优先按同目录同名 plist 配对，缺少 plist 时沿用目标 APP 自动生成规则；孤立 plist 忽略。
- ZIP 解压保留相对目录作为临时识别路径，最终部署仍写入 ElleKit 活动目录；同名 dylib 冲突时明确拒绝，避免静默覆盖。
- 完整合法 DEB 继续统一交给 DPKG。只有 RootHide 环境、Architecture 为 `iphoneos-arm64` 且 `dpkg-deb --contents` 证实存在 `/var/jb/` payload 时，才执行 Rootless → RootHide 转换。
- RootHide 原生 `iphoneos-arm64e` DEB 不重复转换；`Architecture: all` 不转换；Rootless 环境的 Rootless DEB 原样交给 DPKG。
- Native `.dylib`、`.plist`、多文件选择和 ZIP 完全不经过 RootHide DEB 转换器。
- 手动选择 DEB 与未来插件源下载 DEB 共用 `DPKGInstaller`，因此复用同一完整包验证、转换判定和 DPKG 安装链路。
- 转换前保留原始 DEB；转换产物经 `dpkg-deb` 再次验证 Package ID 与 RootHide 架构后才安装。

### RootHide 转换兼容边界

本版采用 Patcher Direct 转换路径：迁移 `/var/jb` payload、将其余根文件系统 payload 放入 `rootfs/`、转换 Mach-O 中 `/var/jb` 绝对依赖和 RPATH、重签名并重打包。尚未实现 Patcher 的 AutoPatches / DynamicPatches 兼容层；含硬编码路径或依赖专用动态补丁的插件，不能仅凭 DEB 转换成功就认定运行兼容。
