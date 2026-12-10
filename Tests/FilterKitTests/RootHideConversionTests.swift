import XCTest
@testable import FilterKitCore

final class RootHideConversionTests: XCTestCase {
    func testRootHideConvertsOnlyRootlessArm64DebWithVarJBPayload() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64", containsRootlessPayload: true), .convert)
    }

    func testRootHideNativeArm64eDebPassesThrough() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64e", containsRootlessPayload: false), .passThrough)
    }

    func testArchitectureAllDebPassesThroughWithoutRootlessPayload() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "all", containsRootlessPayload: false), .passThrough)
    }

    func testRootlessEnvironmentDoesNotConvertRootlessDeb() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootless,
            architecture: "iphoneos-arm64", containsRootlessPayload: true), .passThrough)
    }

    func testRootHideRejectsArm64PackageWithoutRootlessPayload() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64", containsRootlessPayload: false),
            .reject("DEB 标记为 iphoneos-arm64，但包内没有 /var/jb/ 文件布局，不能确认是 Rootless 包"))
    }

    func testUnknownOrRootfulEnvironmentRejectsRootlessDebInsteadOfGuessing() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .unknown,
            architecture: "iphoneos-arm64", containsRootlessPayload: true),
            .reject("无法确认当前越狱环境，拒绝直接安装 Rootless DEB"))
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootful,
            architecture: "iphoneos-arm64", containsRootlessPayload: true),
            .reject("当前不是 RootHide 环境，不能安装 Rootless DEB"))
    }

    func testNonRootlessArchitecturesAreNotTreatedAsRootless() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm", containsRootlessPayload: true),
            .reject("RootHide Direct 转换只支持含 /var/jb/ payload 的 iphoneos-arm64 DEB；当前架构：iphoneos-arm"))
    }
    func testRootHideRejectsArchitectureAllPackageWithRootlessPayload() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "all", containsRootlessPayload: true),
            .reject("RootHide Direct 转换只支持含 /var/jb/ payload 的 iphoneos-arm64 DEB；当前架构：all"))
    }

    func testBundledCCToolsAreMaterializedAsExecutableResources() throws {
        let provider = RootHideMachOToolProvider()
        for name in ["otool", "install_name_tool"] {
            let path = try XCTUnwrap(provider.candidates(named: name).first)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        }
    }

}
