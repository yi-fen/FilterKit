# 在线手动构建接入报告

## 本次变更

- 不增加应用版本号或开发版本号；DEB control 保持 `0.0.9`。
- 新增 GitHub Actions 手动触发工作流，目标可选 `rootless` / `roothide`。
- 使用 `macos-latest`，安装当前 XcodeGen、Theos 构建依赖、`ldid` 和 `dpkg`。
- Rootless 选用 `theos/theos`；RootHide 选用 `roothide/theos`，构建日志记录 Theos commit。
- 新增 SwiftUI App 入口及 XcodeGen `Project.yml`，把现有 Swift Package 模块组合为 iOS App。
- 使用 `ldid -S` 对 App bundle 内的 Mach-O 文件执行 ad-hoc 签名。
- Theos 负责 DEB layout/package；App 二进制由 Xcode 编译。

## 本地验收

- `swift test`：64 项通过，0 失败（Linux Swift 6.2.1）。
- 工作流 YAML、XcodeGen 生成、iOS SDK 编译、ldid 实际签名、Rootless/RootHide Theos 打包：当前 Linux 容器无法执行，必须由 GitHub macOS runner 实际运行后确认。

## 关键边界

- `ldid -S` 仅执行 ad-hoc 签名，不会凭空授予 Apple 私有 entitlement、Persona 99 或 root 权限。
- 当前 `FilterKitFactory` 仍注入 `UnavailableInjectionDeployment` 与 `UnavailablePackageInstaller`。因此即使 DEB 成功生成并安装，真实插件特权部署仍保持 fail-closed。
- Rootless 与 RootHide 必须分别在对应越狱设备安装验收；不能用打包成功代替注入成功。
- Theos 与 Xcode 均使用 runner 当时可用的最新版本，Theos commit 会随构建产物保存，便于复现和审计。
