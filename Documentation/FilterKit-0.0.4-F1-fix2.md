# FilterKit 0.0.4-F1-fix1 修复报告 — 模块解析 / Bundle ID / Sendable / 框架静态化与关闭嵌入 / R7 闪退诊断

## 1. 任务与输入

- 输入：`FilterKit-0.0.4-F1-GitHub-DEB.zip` 源码 + 多轮 macOS Runner 的 GitHub Actions 构建日志。
- 处理方式：按日志报错逐轮定位并修复上传源码；改 Bundle ID 为 `cn.yfen.filterkit`；修复 Swift 6 并发 Sendable 诊断；把动态框架静态化；关闭静态框架的嵌入拷贝；重新打包。
- 基线：仅基于本次上传的 0.0.4-F1 源码修复，未沿用旧树。

## 2. 分轮报错与根因

### R1 模块解析失败（已修）

`RuntimeJailbreakPathProviders.swift:2:8: unable to resolve module dependency: 'FilterKitRuntimeBridge'`。根因：bridge target 在 xcodegen 原生 target 路线下被配成静态库 `library.static`，不产出可被 Swift import 的 Clang modulemap。修复：bridge 改为静态 framework `framework.static`，自动产出 modulemap + umbrella header。

### R2 Bundle ID 调整（已修）

自身 Bundle ID 统一改为 `cn.yfen.filterkit`（见第 4.2 节）。源码/测试里的 `com.example.*`、`com.user.*` 是被管理目标 App 的业务标识，未改。

### R3 Swift 6 Sendable 并发诊断（已修）

#### 报错原文

```
ApplicationBundleScanner.swift:6:16: error: stored property 'fileManager' of
'Sendable'-conforming struct 'ApplicationBundleScanner' has non-Sendable type 'FileManager'

DpkgInventoryScanner.swift:12:70: error: capture of 'fileManager' with non-Sendable
type 'FileManager' in a '@Sendable' closure
```

`note: class 'FileManager' does not conform to the 'Sendable' protocol`。

#### 根因

Swift 6 严格并发下，`FileManager` 是 ObjC 类、非 Sendable，不能作为 Sendable struct 的存储属性，也不能被 `@Sendable` 闭包捕获。

### R4 动态框架被打成独立 dylib 并嵌入（已修）

#### 报错原文（第一轮 Info.plist 报错日志）

```
error: Framework .../FilterKit.app/Frameworks/FilterKitCore.framework
did not contain an Info.plist (in target 'FilterKit' from project 'FilterKit')
** BUILD FAILED **
```

#### 根因

- xcodegen 中 `type: framework` 产出**动态 framework**。日志证据：Core 由 `Ld` 以 `-dynamiclib -install_name @rpath/FilterKitCore.framework/FilterKitCore` 链接成独立 dylib，并被 `Copy` 进 `FilterKit.app/Frameworks/`。
- 该嵌入框架未配置 `GENERATE_INFOPLIST_FILE`，工程内也没有源 `Info.plist`，框架 bundle 内缺 Info.plist，Validate 校验失败。
- 把动态 dylib/framework 部署进 App bundle 的 Frameworks 目录，也越过既定红线。

#### 修复（第一步：静态化）

把 Core 改为静态 framework（`framework.static`）：主二进制以静态 archive 链接进主 App，不产出独立 dylib。

### R5 静态框架仍被嵌入拷贝、缺 Info.plist（本轮）

#### 报错原文（本轮日志）

```
error: Framework .../FilterKit.app/Frameworks/FilterKitCore.framework
did not contain an Info.plist (in target 'FilterKit' from project 'FilterKit')
** BUILD FAILED **（exit 65）
```

#### 根因

R4 静态化已生效：本轮日志中 Core 由 `Libtool -static` 打成静态 archive（不再是 `Ld -dynamiclib`），**二进制已是静态库**。但：

- xcodegen 对 **application target** 的 target 依赖，`embed` 默认 `true`，会生成 Embed Frameworks 拷贝 phase，把静态框架 bundle 也 Copy 进 `FilterKit.app/Frameworks/`。
- 静态框架 bundle 同样不带 Info.plist，于是 Validate 仍报缺 Info.plist。
- 静态库/静态框架本不应嵌入 App，问题不在静态化本身，而在依赖上的 `embed` 默认开关。

#### 修复（第二步：关闭嵌入）

在 App → Core 的 target 依赖上显式 `embed: false`：静态框架只链接进主二进制，不再生成 Embed Frameworks 拷贝 phase，框架 bundle 不进 `App/Frameworks/`。

### R6 fakeroot dylib 架构不匹配导致打包中断（本轮）

#### 报错原文

App 侧已 `** BUILD SUCCEEDED **`，失败在 `gmake package` 打包阶段：

```
dyld[3776]: terminating because inserted dylib '/opt/homebrew/Cellar/fakeroot/2.1.4/lib/libfakeroot.dylib'
could not be loaded: ... (mach-o file, but is an incompatible architecture (have 'arm64', need 'arm64e'))
/opt/homebrew/bin/fakeroot: line 178: 3776 Abort trap: 6
gmake: *** [deb.mk:79: internal-package] Error 134
##[error]Process completed with exit code 2.
```

#### 根因

- theos `deb.mk` 用 `$(FAKEROOT) -r dm.pl ...` 打包，`stage.mk` 用 `$(FAKEROOT) -c` 清理；common.mk 把 `FAKEROOT` 指向自带 fakeroot.sh 包装器，最终调系统 `fakeroot`，通过 `DYLD_INSERT_LIBRARIES` 注入 `libfakeroot.dylib`。
- runner 上该 dylib 为 `arm64`，而进程以 `arm64e` 加载，dyld 拒绝注入并 Abort trap 6，打包中断。
- 在 macOS 上打包越狱 DEB 不需要 fake-root 文件系统，包装器只用来模拟 root 属主；可去掉 fakeroot 注入，直接执行真实打包命令。

#### 修复

新增 fakeroot 透传包装脚本，剥掉 theos 的 `-r` / `-p` / `-c` 标志后直接 `exec` 真实命令；Makefile 在 common.mk 之后重赋值 `FAKEROOT` 指向该脚本，不注入任何 fakeroot dylib。

### R7 编译成功但真机启动闪退（诊断中，未改业务源码）

#### Runner 已确认事实

本轮日志（roothide job）链路全部走完，DEB 有效产出，**不存在"前面流程没完成"**：

- `** BUILD SUCCEEDED **`；ldid 步骤仅签 1 个 Mach-O（Core / bridge 已静态链入主二进制，App bundle 内无残留独立框架二进制）。
- 必需 entitlement 校验通过：`platform-application`、`com.apple.private.security.no-sandbox` 在位。
- `gmake package` 成功打包：`cn.yfen.filterkit_0.0.4-f1_iphoneos-arm64e.deb`；dpkg-deb 校验、Mach-O 判定、Payload 路径匹配 roothide `/Applications/FilterKit.app`、`--contents`、shasum、BUILD-INFO 全部执行通过。

#### 本轮 Runner 实测明细（roothide job，`main-binary-diagnostic.txt`）

- 架构：主二进制 `Mach-O 64-bit executable arm64`，`Non-fat file ... arm64`（单架构 arm64）。
- 动态依赖：`otool -L` 全部为 Foundation / Combine / CoreFoundation / SwiftUI / libobjc / libSystem / libc++ / 系统 `libswift*`，**无 FilterKitCore / FilterKitRuntimeBridge dylib**。
- 符号：`nm -U` 含 `_$s13FilterKitCore…` 定义符号（`T/t`，非 `U` 未定义），Core 代码已链入主二进制。
- bundle 清单：仅主二进制一个 Mach-O；`(no Frameworks dir)`。
- 签名：`codesign -dvvv` 显示 `no signature`、`TeamIdentifier=not set`——ldid ad-hoc 签名不生成标准 CMS 签名，此为既有打包方式的正常表现，非本轮新引入问题。
- 实际嵌入 entitlement（`ldid -e` / `codesign -d --entitlements -` 一致）仅 4 项：`platform-application`、`com.apple.private.security.no-sandbox`、`com.apple.private.security.storage.AppBundles`、`com.apple.private.security.storage.AppDataContainers`。
- 产物：主二进制 1,735,744 字节，`Info.plist` 895 字节，`PkgInfo` 8 字节，`Installed-Size: 1704`。

#### 与旧版 entitlement 的客观差异（C 类待验证项，本轮未改）

旧版 `App/FilterKit.entitlements` 共 5 项，比当前两份环境配置多出：`com.apple.private.persona-mgmt=true`、`com.apple.private.security.no-container=true`、`com.apple.private.security.container-required=false`。缺这三项是否为启动即退根因，日志无法证实；按红线不擅自改 entitlement，是否补回需确认。

#### 结论

编译 / 签名 / staging / 打包 / 校验只保证**链接与打包通过**，不保证运行期可启动。闪退发生在真机运行期，属另一个阶段。源码侧已核：Core 仓库 / 服务 / 路径提供者初始化均为可选返回、nil 安全，无 `try!` / 强解包，启动首屏链路不存在确定性崩溃点。

#### 三类候选根因与本轮日志判定

| 编号 | 候选根因 | 运行期表现 | 本轮 Runner 日志判定 |
|---|---|---|---|
| A | 主二进制残留对静态框架的动态依赖（`LC_LOAD_DYLIB` 仍指向 FilterKitCore / Bridge，而 Frameworks 目录为空） | dyld 启动即 `Library not loaded`，进程未进 App 代码 | **已排除**：`otool -L` 动态依赖全为系统框架 / 系统 Swift dylib，无 FilterKitCore / Bridge dylib；App bundle 内仅主二进制一个 Mach-O，无 Frameworks 目录 |
| B | 静态 archive 未全量链入，运行期缺 Core 类型 / 符号 | `Symbol not found` 或 Swift runtime 实例化崩溃 | **已排除**：`nm -U` 中存在大量 `_$s13FilterKitCore…` 定义符号（`T/t/S/s`，非 `U` 未定义），Core 代码已静态链入主二进制 |
| C | 签名 / entitlement 在设备侧被 amfid 拒（ad-hoc + 现有 entitlement 不被信任；或缺旧版 `no-container` / `container-required=false`） | 进程被系统杀掉，未必产生用户态崩溃栈 | **未定论**：本轮 `ldid -e` / `codesign` 复核嵌入 entitlement 仍为 4 项（`platform-application`、`no-sandbox`、`AppBundles`、`AppDataContainers`），缺旧版 `persona-mgmt` / `no-container` / `container-required=false`；需真机 syslog / amfid 记录定位 |
| D | 进程内 SwiftUI / 初始化崩溃 | 进入 App 代码后异常退出 | **未定论**：Info.plist 采集确认 `UIApplicationSceneManifest`（含 `UISceneConfigurations`）、`UILaunchScreen`、`CFBundleIdentifier=cn.yfen.filterkit`、`MinimumOSVersion=15.0`、`UIDeviceFamily 1,2` 均在位——**缺场景清单这一子因排除**；源码侧已核无 `try!` / 强解包 / 危险全局初始化器，启动首屏链路 nil 安全；进程内 SwiftUI / 运行期异常仍需真机崩溃栈确认 |

#### 本轮落地的只读诊断增强（不改业务逻辑、不碰目标 App）

在 CI 签名步骤之后、staging 之前插入 "Diagnose deployed main binary (read-only)" 步骤，对最终部署主二进制采集：架构（`file` / `lipo -info`）、动态依赖（`otool -L`）、dylib / rpath 加载命令（`otool -l`）、未定义符号（`nm -U` 前 80 行）、App bundle 内 Mach-O 清单与 Frameworks 目录、**Info.plist 全部键（`PlistBuddy -c Print`，核对场景清单 / 启动屏 / 标识是否展开）**，以及签名信息（`codesign -dvvv`）与实际嵌入 entitlement（`ldid -e`、`codesign -d --entitlements -`）；结果写入 artifact `main-binary-diagnostic.txt` 并回显日志；若检出 FilterKitCore / Bridge 残留动态依赖则打印 WARNING。本轮日志已据此排除 A / B；剩余 C / D 待下一轮诊断（含 Info.plist 场景清单）或真机崩溃栈确认。

#### R7 未定论项（已被 R8 真机栈解决）

- 本机 Linux 无 `otool` / `nm` / `ldid` / `lipo`，无法在本地核验主二进制加载命令；R7 期间未拿到真机崩溃报告，业务源码 / entitlement / 部署路径未改动。

### R8 真机崩溃栈定位：`attributesOfItem` 类型强转导致启动 abort（已修）

#### 真机崩溃报告事实（iPhone16,2 / iOS 17.0.2，roothide `.jbroot-` 容器路径）

- 异常：`EXC_CRASH / SIGABRT`，`Abort trap: 6`，`abort() called`，faultingThread 0（`com.apple.main-thread`）。
- 触发线程关键栈帧（自顶向下）：
  1. `libsystem_c abort` → `libswiftCore swift::fatalError` → `swift::swift_dynamicCastFailure` → `swift_dynamicCast`；
  2. `Foundation Dictionary._forceBridgeFromObjectiveC` / `_NativeDictionary.init` / `Dictionary._unconditionallyBridgeFromObjectiveC`；
  3. `FilterKit JailbreakPathContextFactory.init` 默认参数 4 闭包 → `JailbreakPathContextFactory.make()`；
  4. `FilterKitRootView.body.getter`（SwiftUI 首次布局 `SettingsScreen`，其 `pathContext` 存储属性同步构造工厂并 `make()`）。
- 签名侧：`codeSigningTrustLevel=6`、`ValidationCategory=1`、`codeSigningMonitor=2`，栈中**无 amfid / entitlement / code signature 拒绝记录**——排除 C，属 D 类进程内崩溃。

#### 根因

`JailbreakPathContextFactory` 与 `FilesystemEnvironmentDetector` 的默认 `isRegularFile` 闭包用 `FileManager.attributesOfItem(atPath:)` 取属性字典，再 `attrs[.type] as? FileAttributeType` 做强转。该字典经 ObjC 桥接后，`.type` 元素运行期类型并非 `FileAttributeType`，`swift_dynamicCast` 动态类型转换失败 → `swift::fatalError` → `abort()`。崩溃发生在 SwiftUI 首屏同步构造 `SettingsScreen` 时，故表现为"点开即退"。

#### 修复（对齐旧版 3.0 已验证写法）

两处默认 `isRegularFile` 闭包改为基于 `URL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])`：

- `values.isRegularFile == true && values.isSymbolicLink != true`；
- 不再调用 `attributesOfItem`、不再做 `FileAttributeType` 强转，绕开 ObjC 字典桥接强转路径。

`isDirectory`（`fileExists(atPath:isDirectory:)`）与 `isSymbolicLink`（`destinationOfSymbolicLink`）不做类型强转，保持原样；测试均注入自有闭包，签名未变，兼容。

## 3. 改动清单

### 3.1 新增公共 Sendable 盒（R3）

| # | 文件（包内路径） | 目录 | 改动 |
|---|---|---|---|
| 1 | `FilterKit-0.0.4/Sources/FilterKitCore/Shared/SendableFileManager.swift` | `Sources/FilterKitCore/Shared/` | 新增：`@unchecked Sendable` 盒，包装非 Sendable 的 `FileManager`，供 Sendable 类型持有与 `@Sendable` 闭包捕获 |

> `FileManager` 可安全并发使用；`@unchecked Sendable` 只放宽 actor 隔离，不额外提供数据竞争保护，安全性依赖底层 FileManager 的线程安全。

### 3.2 `ApplicationBundleScanner.swift`（R3）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/Sources/FilterKitCore/L5Platform/Inventory/ApplicationBundleScanner.swift` | `Sources/FilterKitCore/L5Platform/Inventory/` | 裸 `FileManager` 存储属性改为私有 `SendableFileManager` 盒持有；公开只读 `fileManager` 计算属性对外保持原接口 |

前后对照：

```swift
// 前
public struct ApplicationBundleScanner: Sendable {
    public let fileManager: FileManager
    public init(fileManager: FileManager = .default) { self.fileManager = fileManager }

// 后
public struct ApplicationBundleScanner: Sendable {
    private let fm: SendableFileManager
    public var fileManager: FileManager { fm.fileManager }

    public init(fileManager: FileManager = .default) {
        self.fm = SendableFileManager(fileManager)
    }
```

### 3.3 `DpkgInventoryScanner.swift`（R3）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/Sources/FilterKitCore/L5Platform/Inventory/DpkgInventoryScanner.swift` | `Sources/FilterKitCore/L5Platform/Inventory/` | `@Sendable` 闭包改为捕获 Sendable 盒 `fm`，不再捕获裸 `FileManager`；`fileManager` 参数仍按原接口传给 `resolveListURL` |

前后对照：

```swift
// 前
let pathExists: @Sendable (String) -> Bool = fileExists ?? { fileManager.fileExists(atPath: $0) }

// 后
let fm = SendableFileManager(fileManager)
let pathExists: @Sendable (String) -> Bool = fileExists ?? { fm.fileManager.fileExists(atPath: $0) }
```

### 3.4 框架静态化（R4，`project.yml`）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/project.yml` | 工程根 | `FilterKitCore` 的 `type: framework` 改为 `type: framework.static`；`DEFINES_MODULE: YES`、`SKIP_INSTALL: YES` 保留 |

```yaml
# 前
FilterKitCore:
  type: framework

# 后
FilterKitCore:
  type: framework.static
```

### 3.5 关闭静态框架嵌入（R5，`project.yml`）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/project.yml` | 工程根 | App → Core 的 target 依赖加 `embed: false`，不生成 Embed Frameworks 拷贝 phase |

```yaml
# 前
FilterKit:
  dependencies:
    - target: FilterKitCore

# 后
FilterKit:
  dependencies:
    - target: FilterKitCore
      embed: false
```

> Core → bridge 依赖未加 `embed`：Core 是非 application target，`embed` 默认 `false`，本轮日志中 bridge 也未被拷贝进 App Frameworks，无需改动。

### 3.6 fakeroot 透传包装（R6，`Build/Scripts/`、`Makefile`）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/Build/Scripts/fakeroot-pass-through.sh` | `Build/Scripts/` | 新增：剥掉 theos fakeroot 标志（`-r` / `-p <path>` / `-c`）后 `exec` 真实命令，不注入 fakeroot dylib |
| `FilterKit-0.0.4/Makefile` | 工程根 | common.mk 之后重赋值 `FAKEROOT := bash "$(CURDIR)/Build/Scripts/fakeroot-pass-through.sh"`，替换 theos 默认 fakeroot 包装器 |

```makefile
# Makefile（include common.mk 之后）
FAKEROOT := bash "$(CURDIR)/Build/Scripts/fakeroot-pass-through.sh"
```

> `brew install ... fakeroot` 保留在 CI 安装步骤中，但打包不再通过 fakeroot 注入 dylib；透传脚本只改变打包属主模拟方式，不涉及部署、注入、插件目录写入或 entitlements。

### 3.7 CI 主二进制只读诊断步骤（R7，`.github/actions/build-deb/action.yml`）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/.github/actions/build-deb/action.yml` | `.github/actions/build-deb/` | 在 ldid 签名步骤后、staging 前新增 "Diagnose deployed main binary (read-only)" 步骤：采集架构 / `otool -L` / 加载命令 / `nm -U` / bundle Mach-O 清单 / Frameworks 目录 / Info.plist 全部键 / 签名与嵌入 entitlement，写入 artifact `main-binary-diagnostic.txt`；检出静态框架残留动态依赖时打印 WARNING。纯只读，不改二进制、不碰业务逻辑。 |

> 该步骤只做诊断采集，不修改主二进制、不新增 dylib / framework 部署、不调整 entitlement 或安装路径；根因定位后再评估业务侧是否需要改动。

### 3.8 修复 `attributesOfItem` 类型强转启动 abort（R8，Core 平台层）

| 文件（包内路径） | 目录 | 改动 |
|---|---|---|
| `FilterKit-0.0.4/Sources/FilterKitCore/L5Platform/Inventory/JailbreakPathContextFactory.swift` | `Sources/FilterKitCore/L5Platform/Inventory/` | 默认 `isRegularFile` 闭包由 `attributesOfItem` + `as? FileAttributeType` 改为 `URL.resourceValues(forKeys: .isRegularFileKey, .isSymbolicLinkKey)`，`values.isRegularFile == true && values.isSymbolicLink != true`；消除 ObjC 字典桥接动态类型转换失败导致的 `swift::fatalError` / `abort()`。 |
| `FilterKit-0.0.4/Sources/FilterKitCore/L5Platform/Detection/FilesystemEnvironmentDetector.swift` | `Sources/FilterKitCore/L5Platform/Detection/` | 同上：默认 `isRegularFile` 闭包改用 `URL.resourceValues`，去除 `attributesOfItem` 与 `FileAttributeType` 强转。 |

## 4. 历史改动（已并入本包）

### 4.1 模块解析修复（R1，`project.yml`）

桥接 target 从静态库改为静态 framework（`framework.static`），自动产出 Clang modulemap + umbrella header，解决 Swift `import FilterKitRuntimeBridge` 无法解析；`SKIP_INSTALL: YES` 避免单独安装。

### 4.2 Bundle ID 调整（R2，`project.yml`、`control`）

| Target / 项 | 修复前 | 修复后 |
|---|---|---|
| bundleIdPrefix | `com.filterkit` | `cn.yfen` |
| FilterKitCore（framework） | `com.filterkit.core` | `cn.yfen.filterkit.core` |
| FilterKitCoreTests（test bundle） | `com.filterkit.coretests` | `cn.yfen.filterkit.coretests` |
| FilterKit（application） | `com.filterkit.app` | `cn.yfen.filterkit` |
| DEB 包名（`control`） | `com.filterkit.app` | `cn.yfen.filterkit` |

## 5. 未改动文件（已核对，零改动）

- `FilterKit-0.0.4/Package.swift`：SPM 产品本就是 `.library`，由 SPM 决定链接方式，无需随 xcodegen 路线改。
- `Sources/FilterKitRuntimeBridge/*`、其余 Scanner/Detector/Service、Core 业务源码与测试接口。
- CI 工作流与既有脚本：`.github/workflows/build-deb.yml`、`Build/Scripts/sign-app-ldid.sh`、`Tools/theos-prefix.mk`、`Config/*` 未改；`.github/actions/build-deb/action.yml` 在 R7 仅新增只读主二进制诊断步骤（见 3.7），未改其构建 / 打包 / 校验逻辑。R6 新增 `fakeroot-pass-through.sh` 并改 `Makefile` 的 `FAKEROOT` 赋值。
- 测试：`Tests/FilterKitCoreTests/*`（调用方式未变，`fileExists` 闭包注入接口保留）。
- 源码/测试中作为业务数据出现的 `com.example.*`、`com.user.*` 是被管理目标 App 的标识，与自身 Bundle ID 无关，未改。

## 6. 红线核对（未越过）

- 未改目标 App Mach-O、未插 `LC_LOAD_DYLIB` / rpath、未做 CoreTrust / 签名 / entitlement 放行。
- 未把 dylib / framework 部署进 App bundle 的 Frameworks 目录（R4 静态化 + R5 `embed: false` 后 Core 不嵌入 App Frameworks）。
- 未引入第二套注入后端，未重构现有目录投放 / DPKG / 特权执行 / 卸载回收链路。

## 7. 验证边界（重要）

- 本机为 Linux x86_64，无 `swiftc` / `xcodegen` / `xcodebuild` / `ldid`，**未能在本地编译验证**。工程与并发配置依据 XcodeGen / Apple 官方文档与日志产物证据确定。
- 编译与打包结论**以下次 macOS Runner（GitHub Actions）实际构建为准**。重跑 `FilterKit 0.0.4-F1 DEB Build` 后确认：
  1. 不再出现 Sendable / non-Sendable / 闭包捕获报错；
  2. `FilterKitRuntimeBridge.framework` 的 `Modules/module.modulemap` 正常生成；
  3. Core 走静态 archive（Libtool `-static`），**不再被 Copy** 进 `FilterKit.app/Frameworks/`，无 Info.plist 缺失报错；
  4. 产物主 App Bundle ID 为 `cn.yfen.filterkit`；
  5. 打包阶段不再注入 fakeroot dylib（无 arm64/arm64e 架构报错、无 Abort trap 6），`gmake package` 正常出包；
  6. 两个目标（rootless / roothide）各产出 1 个 DEB，Mach-O 与安装路径校验通过。

### 若 Runner 仍报问题的下一步排查点

- 若再有非 Sendable 类型被存进 Sendable 类型：沿用 `SendableFileManager` 同款 `@unchecked Sendable` 盒包装，或改为方法内局部创建。
- 若提示公开头未进 umbrella / 头找不到：在 bridge target 的 source 上显式标注 `headerVisibility: public`。
- 若静态框架链接出现重复符号：给对应 target 显式关闭 `-ObjC`（`requiresObjCLinking: false`，纯 Swift / 纯 C 无分类扩展时）。
- 若关闭 embed 后主二进制链接不到 Core 符号：核对静态 archive 是否被链接进主二进制、`FRAMEWORK_SEARCH_PATHS` 是否包含 `BUILT_PRODUCTS_DIR`；仍不通过时再评估备选（为静态框架补 `GENERATE_INFOPLIST_FILE: YES` 仅让被拷贝的 bundle 带 plist，属保留嵌入的退路，需在红线内另行评估）。
- 若打包仍调系统 fakeroot 并报架构不匹配：确认 `Makefile` 中 `FAKEROOT` 重赋值在 `include $(THEOS)/makefiles/common.mk` 之后、脚本路径相对 `$(CURDIR)` 正确；必要时在 `gmake package` 命令行显式传 `FAKEROOT=bash Build/Scripts/fakeroot-pass-through.sh`。

## 8. 打包范围说明

- 基线包内为主体源码：`Sources/`、`App/`、`Tests/`、工程文件、CI、`Build/`、`Config/`、`Tools/`、`Makefile`、`control`、`README.md`、工程文档 `Documentation/*.md`。
- 未纳入：`Documentation/历史研究档/`（旧版源码快照、上游克隆、旧版原始压缩包及 `otool` / `install_name_tool` 二进制等研究材料）。
- 包内未包含编译产物、`.xcodeproj`、DerivedData、`.build` 或设备私有数据。

## 9. 本轮交付：手动触发的 CI 在线出 DEB 流水线

基线 0.0.4 源码内已补齐整套在线构建流水线，可在 GitHub Actions 手动触发、按越狱环境分别出包。

### 9.1 流水线文件清单（包内路径）

| # | 文件（包内路径） | 作用 |
|---|---|---|
| 1 | `FilterKit-0.0.4/.github/workflows/build-deb.yml` | 手动触发工作流（`workflow_dispatch`），选项 `both` / `rootless` / `roothide`；两个独立 job 分别调 composite action |
| 2 | `FilterKit-0.0.4/.github/actions/build-deb/action.yml` | 单环境构建复合动作：工具链校验 → 装打包工具 → 装匹配 Theos → xcodegen → xcodebuild 编译 → ldid 签名 → 只读诊断 → 解析 prefix 暂存 → 打包校验 → 上传 artifact |
| 3 | `FilterKit-0.0.4/Makefile` | Theos 空包目标（`null.mk`），不产第二个可执行；`FAKEROOT` 重赋值指向透传脚本 |
| 4 | `FilterKit-0.0.4/control` | DEB 元数据：包名 `cn.yfen.filterkit`、版本 `0.0.4-f1`、架构 `iphoneos-arm64`、依赖 `firmware (>= 15.0)` |
| 5 | `FilterKit-0.0.4/Tools/theos-prefix.mk` | 供 action 解析 `THEOS_PACKAGE_INSTALL_PREFIX`（rootless `/var/jb`、roothide `/`） |
| 6 | `FilterKit-0.0.4/Build/Scripts/fakeroot-pass-through.sh` | 剥掉 Theos fakeroot 标志后 `exec` 真实命令，不注入 fakeroot dylib，规避 arm64/arm64e 架构不匹配 |
| 7 | `FilterKit-0.0.4/Build/Scripts/sign-app-ldid.sh` | 找 Mach-O：主二进制带 `Config/*` entitlement、其余空签；`ldid -e` 校验 `platform-application`、`no-sandbox` 在位 |
| 8 | `FilterKit-0.0.4/Config/RootHide.entitlements`、`Config/Rootless-Dopamine.entitlements` | 两环境签名 entitlement，按 `JAILBREAK_TARGET` 选择 |

### 9.2 在线构建链路（Runner 侧执行顺序）

1. 校验 macOS / Xcode / iPhoneOS SDK；安装 `xcodegen dpkg ldid make fakeroot`。
2. 克隆匹配 Theos：rootless `theos/theos`（scheme `rootless`），roothide `roothide/theos`（scheme `roothide`）。
3. `xcodegen generate --spec project.yml` 生成 `FilterKit.xcodeproj`。
4. `xcodebuild -scheme FilterKit -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`。
5. ldid 按环境签 entitlement；只读诊断采集架构 / `otool -L` / 加载命令 / `nm -U` / Mach-O 清单 / 签名与嵌入 entitlement，写入 `main-binary-diagnostic.txt`。
6. 解析安装 prefix，`ditto` 到 `layout{prefix}/Applications/FilterKit.app`。
7. `gmake package FINALPACKAGE=1` 出包；校验 DEB 数量=1、Mach-O、Payload 路径匹配环境，生成 SHA256 与 BUILD-INFO，上传 artifact。

### 9.3 触发方式

仓库 Actions 页 → **FilterKit 0.0.4-F1 DEB Build** → Run workflow → 选 `both` / `rootless` / `roothide`；每个目标独立构建并上传为单独 artifact（`FilterKit-{target}-0.0.4-F1.deb`）。
