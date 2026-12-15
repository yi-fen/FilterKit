# FilterKit 0.0.5-fix 修复报告

## 一、本轮 Runner 日志判定

- 仓库 `yi-fen/FilterKit`，commit `94c5b94671293e078a57a6783332de94d532281a`，roothide job，Xcode 26.6 / iPhoneOS26.5.sdk / arm64-apple-ios15.0 / Swift 6。
- 结论：**Core target 已编译通过**；失败点前移到 **App target**：`SwiftCompile FilterKitApp.swift`，`##[error] Process completed with exit code 65`；ldid 签名、诊断、staging、DEB 打包、上传全部 `skipped`。
- 编译错误：

```
App/FilterKitApp.swift:491:24: error: static property 'cache' is not concurrency-safe
because non-'Sendable' type 'NSCache<NSString, UIImage>' may have shared mutable state
    private static let cache = NSCache<NSString, UIImage>()
note: generic class 'NSCache' does not conform to the 'Sendable' protocol
note: add '@MainActor' to make static property part of global actor 'MainActor'
note: nonisolated(unsafe) disable concurrency-safety checks if accesses are protected by an external synchronization mechanism
```

伴随一条警告（不阻断）：`FilterKitApp.swift:280:40: warning: no calls to throwing functions occur within 'try' expression`。

## 二、根因

`ApplicationIconProvider`（private enum）内的静态缓存 `cache: NSCache<NSString, UIImage>` 是全局静态存储属性。Swift 6 并发安全下，全局静态属性必须由 Sendable 类型或全局 actor 隔离持有；`NSCache` 不声明 `Sendable`，因此报并发不安全。

与前轮 FileManager 存储属性同类：都是 ObjC 非 Sendable 类型进入并发隔离面。

## 三、改动清单（1 个文件，2 处）

### `App/FilterKitApp.swift`

1. **静态缓存并发标注**（第 491 行）：

   ```swift
   // 改前
   private static let cache = NSCache<NSString, UIImage>()
   // 改后
   nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
   ```

   依据：`NSCache` 内部自带锁、跨线程读写安全，满足 `nonisolated(unsafe)` 的外部同步前提；编译器 note 亦给出此方案。相较 `@MainActor`，不改 `icon(...)` 的调用隔离，View 线程访问路径不变。

2. **去除多余 `try?`**（第 280 行）：`relationsBestEffort(for:)` 签名为非 throws（`-> Set<PluginApplicationRelation>`），外层 `try?` 与 `?? []` 为冗余写法，删除以消除警告：

   ```swift
   // 改前
   let origins = (try? OriginalFilterRelationParser.relationsBestEffort(for: plugin).filter { $0.bundleIdentifier == current.bundleIdentifier }.map(\.origin)) ?? []
   // 改后
   let origins = OriginalFilterRelationParser.relationsBestEffort(for: plugin).filter { $0.bundleIdentifier == current.bundleIdentifier }.map(\.origin)
   ```

## 四、复扫结论

- 全仓其余 `try?` 均包裹真正会抛错的 API（`Data(contentsOf:)`、`JSONDecoder.decode`、`resourceValues`、`FileManager` 方法、`propertyList`、`bundleIdentifiers(from:)` 等），保留不动。
- 除 `cache` 外，其余静态属性均为 String 字面量（`FilterKitVersion` marketing/build/revision），属 Sendable 值类型，无并发隐患。
- 未发现第二个非 Sendable 全局静态持有。

## 五、既有修复并入情况

R1 bridge 静态框架、R2 Bundle ID `cn.yfen.*`、R4 Core 静态化、R5 关闭 embed、R6 fakeroot 透传、R8 `resourceValues` 强转修复、前轮 controller 的 FileManager 盒包裹与尾部结构闭合，均已在本基线内。

## 六、边界与待办

- 本机 Linux 无 Apple 工具链（无 `swiftc`/`xcodegen`/`xcodebuild`/`ldid`），未本地编译；是否通过、能否出 DEB，以**下次 macOS Runner** 为准，本报告不声称已产出可安装 DEB。
- entitlement 旧版三项（`persona-mgmt` / `no-container` / `container-required=false`）是否补回，仍属 entitlement 放行边界，待确认后再改，本轮未动。
- 红线遵守：未改目标 App Mach-O，未插 `LC_LOAD_DYLIB`/rpath，未做 CoreTrust/签名/entitlement/owner installd 处理，未把 dylib/framework 部署进 App Frameworks，未引入第二套注入后端。
