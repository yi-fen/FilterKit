// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FilterKit",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [.library(name: "FilterKit", targets: ["FilterKit", "FKZipSupport"])],
    targets: [
        .target(name: "FilterKit", dependencies: ["FKZipSupport"], exclude: ["L4Data/README.md"]),
        .target(name: "FKZipSupport", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("z")]),
        .testTarget(name: "FilterKitTests", dependencies: ["FilterKit"], resources: [.copy("Fixtures")])
    ]
)
