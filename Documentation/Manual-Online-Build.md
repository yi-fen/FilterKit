# FilterKit 手动在线构建

本构建不修改应用版本号或开发版本号。通过 GitHub Actions 的 `workflow_dispatch` 手动触发，选择 `rootless` 或 `roothide`，在 `macos-latest` 上使用当前 Xcode、XcodeGen、Theos 对应发行版及 `ldid` 构建并签名应用 Mach-O，再由 Theos 生成 DEB。

## 重要边界

- Rootless 使用 `theos/theos`；RootHide 使用 `roothide/theos`。构建日志记录 Theos commit，避免只记录浮动的 latest 标签。
- `ldid -S` 是越狱环境常用的 ad-hoc 签名，不会授予 Apple 私有 entitlement，也不会自动赋予 Persona 99/root 权限。
- Rootless/RootHide DEB 是不同目标产物，必须分别构建、分别在对应设备验收。
- 本工程的部署后端仍为 fail-closed；成功生成 DEB 不代表真实特权部署或 ElleKit 加载已打通。
- 当前版本号保持 `0.0.9`，没有增加版本或开发版本号。
