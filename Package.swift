// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FilterKit",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [.library(name: "FilterKitCore", targets: ["FilterKitCore", "FKZipSupport"])],
    targets: [
        .target(name: "FilterKitCore", dependencies: ["FKZipSupport"], path: "Sources/FilterKit", exclude: ["L4Data/README.md"], resources: [.process("Resources")]),
        .target(name: "FKZipSupport", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("z")]),
        .testTarget(name: "FilterKitTests", dependencies: ["FilterKitCore"], resources: [.copy("Fixtures")])
    ]
)
