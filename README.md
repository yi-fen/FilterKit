# FilterKit 0.0.18 正式版

基于 FilterKit 0.0.15 正式版继续完善 Applications Native 插件部署生命周期。

## 本轮重点

- Native 首次安装与重复安装/升级区分。
- 仅凭完整 FilterKit Native 安装记录和精确文件路径授权升级。
- 替换前核对 DPKG 文件归属；DPKG 拥有或归属查询不确定时不覆盖。
- 新文件临时部署、备份旧文件、发布后验证；失败时恢复旧文件。
- Installation Record 成为 Native 管理归属的权威记录，旧 Registry 保留兼容。
- 注入结果明确区分文件部署完成与运行时实际加载，避免虚报加载成功。

## 架构

保持冻结的 FilterKit 2.0：六层逻辑架构、单一主工程、统一业务入口、统一数据中心、Native/DPKG 双执行路径、动态越狱路径适配、动态 ElleKit 布局解析。

## 验证边界

本轮没有添加测试专用代码，仅运行仓库原有测试。Linux Swift Package 测试不等同于 Xcode/iOS 编译、ldid 最终签名、Dopamine persona 99 真机执行或 ElleKit 运行时加载验收。


## 在线构建

GitHub Actions 支持分别构建 Rootless 与 roothide DEB：Rootless 使用官方 Theos，roothide 使用 roothide/Theos；Rootful 不在支持范围内。构建方式与签名边界见 `Documentation/0.0.17-在线构建与Rootless-roothide-DEB流程.md`。


构建工作流已调整为两个直接、独立的 Job：`build-rootless` 与 `build-roothide`。根据 workflow_dispatch 输入条件启用，不再设置 `select-targets` 前置 Job，也不再动态生成 matrix。两 Job 复用同一 composite action 的步骤，但分别安装和使用匹配的 Theos。


## 0.0.18 注入部署验证修复

- 修复 GNU/coreutils stat 与 Darwin/BSD stat 参数格式不兼容导致的所有者误判。
- 部署后所有者验证依次尝试 GNU `stat -c` 与 BSD `stat -f`，仅接受严格的数字 `uid:gid` 输出。
- 将“无法读取所有者”和“所有者确实不是 root:wheel”区分反馈，避免把 stat 文件系统信息误报为文件所有者。
