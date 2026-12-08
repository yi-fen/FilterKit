# FilterKit 六层架构与依赖规则

```text
FilterKit
├── L1 Presentation
│   ├── Applications
│   ├── Plugins
│   ├── Sources
│   └── Settings
├── L2 SharedState
│   ├── FilterKitStore
│   ├── ApplicationState
│   ├── PluginState       (后续有真实状态需求时建立)
│   ├── SourceState       (后续有真实状态需求时建立)
│   ├── EnvironmentState  (后续有真实状态需求时建立)
│   └── OperationState    (后续有真实状态需求时建立)
├── L3 ApplicationServices
│   ├── ApplicationService
│   ├── PluginService       (后续阶段)
│   ├── InjectionService   (后续阶段)
│   ├── PackageService     (后续阶段)
│   ├── SourceService      (后续阶段)
│   ├── BackupService      (后续阶段)
│   ├── EnvironmentService (后续阶段)
│   └── TransactionService (后续阶段)
├── L4 Core
│   ├── Domain
│   ├── Policies
│   ├── Contracts
│   ├── Events
│   └── Errors
├── L5 PlatformAbstraction
│   ├── Environment
│   ├── Filesystem
│   ├── PathResolution
│   ├── InjectionRuntime
│   ├── PackageManager
│   ├── ApplicationDiscovery
│   └── PrivilegedExecution
└── L6 PlatformImplementations
    ├── Apple
    ├── Jailbreak
    ├── Injection
    ├── PackageManagement
    └── PrivilegedExecution
```

## 0.0.2 实际落地边界

目录树中标注“后续阶段”的模块目前不创建空目录、空 Swift 文件或无效协议。只在功能和调用链进入开发时建立实现。

SwiftPM target 依赖关系：

```text
FilterKitCore
   ↑
FilterKitPlatformAbstraction
   ↑                         ↖
FilterKitApplicationServices  FilterKitPlatformImplementations
   ↑                         ↗
FilterKitSharedState
   ↑
FilterKitPresentation

FilterKitComposition (最外层组装点：依赖 Service、SharedState、PlatformImplementations)
```

更精确地说，L3 Service 只依赖 L4 Core 和 L5 Abstraction；L6 实现 L5 协议；Composition Root 在最外层负责把具体 Provider 注入 Service。L1 不允许直接访问 L6 或绕过 Store 扫描。

## 必须保持的规则

- Core 不导入 UIKit 私有框架、越狱工具、注入运行时或包管理器实现。
- 页面不持有独立应用列表缓存，不自行扫描设备。
- Provider 只负责采集平台数据；Service 负责规范化业务数据；Store 负责共享状态；View 负责展示。
- 未知应用类型保持 `unknown`，不得以猜测结果触发注入或特权操作。
- 私有 API 不可用时，Applications 扫描显示受限状态；其他主页和非依赖能力不应因此整体关闭。
