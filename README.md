# FilterKit 0.1.0 正式版

本版本以 FilterKit 0.0.28 正式版为基线，进行代码审计、导入权限链修复和注入批处理效率优化。不新增用户功能，不改变六层架构、插件管理规则、DPKG 管理权或 ElleKit 部署目录策略。

## 本版重点

- 修复跨容器文件导入：在安全作用域和 `NSFileCoordinator` 读取期间，将用户选择的文件以分块只读方式快照到 FilterKit 私有临时工作区；后续识别、ZIP 解压、DPKG 安装和 Native 数据流部署只访问本地快照，不再尝试向外部提供者的 `Documents` 或原始容器写入。
- Security Scope 生命周期由统一文件访问服务持有，覆盖协调读取、快照、识别和完整安装过程；结束后自动释放作用域并清理快照目录。
- 保留原文件名，维持 Dylib/Plist 同名配对和多文件选择行为；不同来源出现同名文件时明确拒绝，防止错误配对。
- Native ZIP 多组件安装时，活动 ElleKit 目录只解析一次，DPKG `status` 与 `info/*.list` 归属索引只扫描一次，减少重复文件系统访问。
- 保留 persona 99、socket 分块传输、ElleKit 目录内临时文件、原子发布、权限设置和部署后文件验证。
- 完整 DEB 仍交由 DPKG；RootHide DEB 转换逻辑、Rootless/RootHide 路径识别及现有插件管理规则不变。

## 审计边界

- 不删除仍承担 Rootless、RootHide 或 DPKG 运行职责的适配代码。
- 历史版本开发记录保留为文档，不参与编译；不把历史文档误删为运行时代码。
- 不新增 Mach-O/ObjC 适配功能；研究一、研究二冻结规格留待后续独立开发。
- 发布源码包不包含 `.build`、DerivedData、Xcode 用户状态或其他本机编译产物。

## 构建

保持单一 XcodeGen 工程与现有在线 macOS Runner 构建方式。版本号：`0.1.0`，Build：`28`。
