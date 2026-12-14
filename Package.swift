// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FilterKit",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [.library(name: "FilterKitCore", targets: ["FilterKitCore"])],
    targets: [
        .target(name: "FilterKitRuntimeBridge", path: "Sources/FilterKitRuntimeBridge", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .target(name: "FilterKitCore", dependencies: ["FilterKitRuntimeBridge"], path: "Sources/FilterKitCore"),
        .testTarget(name: "FilterKitCoreTests", dependencies: ["FilterKitCore"])
    ]
)
