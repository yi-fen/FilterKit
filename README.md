# FilterKit 0.1.5 正式版（Build 35）

## 版本基线

本版本基于实际 `FilterKit-0.1.1-正式版` 源码继续修改。0.1.1 的文件授权入口、ZIP/DEB 格式识别、RootHide 完整 DEB 转换、Tweakinject 扩展关联写入，以及 0.0.26 已验证的 Native persona 99 + `cp` 部署链均予以保留。

## 0.1.2 本轮改进

- 安装流程调整为“本次选择先完成识别与检查，再执行安装”，降低批次安装过程中途才发现格式错误的概率。
- Native 组件按 Dylib 内容及 Plist 配置进行批次去重；指纹命中后仍逐字节比较，不会仅凭哈希相同就跳过不同文件。
- 相同 DEB 在同一批次只执行一次 DPKG 安装；指纹命中后同样逐字节确认。
- 已在 FilterKit 私有临时目录中的 Dylib 直接作为 persona 99 `cp` 源文件，避免再制作一份完整 Dylib 副本。
- 已在授权暂存目录中的 DEB 直接进入 DPKG 检查和安装，不再重复暂存；外部调用仍保留安全复制路径。
- 大型 Dylib 的指纹和精确比较采用 256 KiB 分块读取，避免一次性加载整个文件。

## 安装与管理边界

- ZIP：解析归档并提取 Dylib/Plist 组件；支持多个组件及同名配对。
- 单独 Dylib：优先使用配套 Plist；缺少 Plist 时进入自动生成入口。
- Dylib + Plist：校验 Filter 配置后成对部署。
- 完整合法 DEB：交由 DPKG 管理；RootHide 转换仍按既有环境、架构和 payload 条件执行。
- Native：继续使用 persona 99 + `cp`、同目录临时文件、权限设置、原子发布和完整性校验；普通 APP 进程不直接写 ElleKit 受保护目录。
- 不增加常驻 RootDaemon 或 Helper。

## 尚未完成的能力

- 无 Plist Dylib 当前仍按目标 Bundle ID 生成最小 ElleKit `Filter.Bundles` 配置。Mach-O 离线解析和 ObjC 元数据提取尚未完整接入，不能称为真正的智能适配，也不能保证每个插件因此生效。
- 非完整/不规范 DEB 的 ar/data.tar 载荷提取及 Native/DPKG 自动分流尚未实现。
- Native ZIP 批次已增加补偿式回滚，但不是文件系统级原子事务；若系统强制终止进程或回滚命令本身失败，仍需检查实际 ElleKit 目录。

## 验证状态

- Linux Swift Package：61 项测试通过（含本版新增批次回滚与扩展关联幂等测试）。
- 尚未使用 Xcode/iOS SDK 编译 iOS App。
- 尚未在越狱真机验收 Native 注入、persona 99 文件访问、DPKG 安装、RootHide 转换及第三方 Documents File Provider 行为。主机单元测试不能替代真机验收。

## 工程构建

工程保留 `Project.yml`、Swift Package、Theos/在线构建脚本及双越狱环境构建配置。iOS App 的正式构建仍需 macOS + Xcode/iOS SDK 环境。

## 0.1.3 本轮改进（Build 33）

- 新增 `NativeDeploymentExecutor`，统一 Native 部署、Plist 配置替换和文件卸载的 L6 执行入口。
- 扩展关联修改统一通过 persona 99 发布 Tweakinject Plist，增加目标目录权限检查、发布前后内容比较和结果验证。
- Native 部署先检查正式目标冲突，再创建临时文件，减少无效复制。
- 同批次同名但内容/配置不同的 Dylib 明确报告冲突，避免错误覆盖。
- 保留 0.0.26 persona 99 + cp 原子发布执行方式；不使用 0.0.28 Socket + cat 方案。


## 0.1.5 本轮改进（Build 35）

- ZIP 内多个 Native 组件改为批次事务：先完成组件指纹、同名目标和 DPKG 归属预检，再开始部署；任一组件部署失败时，按逆序删除本批次此前新发布的组件。
- 已经存在且内容完全一致的组件会被识别为既有状态，批次回滚不会删除它们。
- 批次回滚复用已准备的 persona 99 执行上下文及 `rm` 命令路径，不为每个回滚组件重复进行身份预检。
- 扩展关联增加幂等处理：重复添加不会重复写入；原始 Filter 已包含目标 Bundle ID 时，不再额外创建扩展关联记录。
- 扩展关联写入前后校验 Plist；FilterKit 私有 OverrideRecord 提交失败时，同时恢复原始 Plist 和原有状态记录，并分别报告恢复失败。
- 增加 Bundle ID 基础格式校验，避免空值或包含空白字符的错误关联写入。
- 完整 DEB 仍由 DPKG 管理；RootHide 转换和 0.0.26 persona 99 + cp Native 部署路径保持不变。
