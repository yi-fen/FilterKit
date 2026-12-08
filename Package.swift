// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FilterKit",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [
        .library(name: "FilterKitCore", targets: ["FilterKitCore"]),
        .library(name: "FilterKitPlatformAbstraction", targets: ["FilterKitPlatformAbstraction"]),
        .library(name: "FilterKitPlatformImplementations", targets: ["FilterKitPlatformImplementations"]),
        .library(name: "FilterKitApplicationServices", targets: ["FilterKitApplicationServices"]),
        .library(name: "FilterKitSharedState", targets: ["FilterKitSharedState"]),
        .library(name: "FilterKitPresentation", targets: ["FilterKitPresentation"]),
        .library(name: "FilterKitComposition", targets: ["FilterKitComposition"]),
        .library(name: "FilterKitApplePrivateBridge", targets: ["FilterKitApplePrivateBridge"]),
        .library(name: "FilterKitZipSupport", targets: ["FilterKitZipSupport"]),
        .executable(name: "FilterKitPrivilegedWorker", targets: ["FilterKitPrivilegedWorker"])
    ],
    targets: [
        .target(name: "FilterKitCore"),
        .target(name: "FilterKitZipSupport", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "FilterKitPlatformAbstraction", dependencies: ["FilterKitCore"]),
        .target(name: "FilterKitPlatformImplementations", dependencies: ["FilterKitCore", "FilterKitPlatformAbstraction", "FilterKitZipSupport", .target(name: "FilterKitApplePrivateBridge", condition: .when(platforms: [.iOS]))]),
        .target(name: "FilterKitApplePrivateBridge", path: "Sources/FilterKitApplePrivateBridge", sources: ["FilterKitApplePrivateBridge.m"], publicHeadersPath: "include", linkerSettings: [.linkedFramework("Foundation", .when(platforms: [.iOS])), .linkedFramework("UIKit", .when(platforms: [.iOS])), .linkedFramework("CoreFoundation", .when(platforms: [.iOS]))]),
        .executableTarget(name: "FilterKitPrivilegedWorker", dependencies: ["FilterKitPlatformAbstraction", .target(name: "FilterKitApplePrivateBridge", condition: .when(platforms: [.iOS]))]),
        .target(name: "FilterKitApplicationServices", dependencies: ["FilterKitCore", "FilterKitPlatformAbstraction"]),
        .target(name: "FilterKitSharedState", dependencies: ["FilterKitCore", "FilterKitApplicationServices"]),
        .target(name: "FilterKitPresentation", dependencies: ["FilterKitCore", "FilterKitSharedState"]),
        .target(name: "FilterKitComposition", dependencies: ["FilterKitApplicationServices", "FilterKitPlatformImplementations", "FilterKitPlatformAbstraction", "FilterKitSharedState"]),
        .testTarget(name: "FilterKitCoreTests", dependencies: ["FilterKitCore"]),
        .testTarget(name: "FilterKitApplicationTests", dependencies: ["FilterKitCore", "FilterKitPlatformAbstraction", "FilterKitApplicationServices", "FilterKitSharedState", "FilterKitPlatformImplementations"], resources: [.copy("Fixtures")])
    ]
)
