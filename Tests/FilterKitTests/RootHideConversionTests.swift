import XCTest
@testable import FilterKitCore

final class RootHideConversionTests: XCTestCase {
    func testBundledCCToolsAreMaterializedAsExecutableResources() throws {
        let provider = RootHideMachOToolProvider()
        for name in ["otool", "install_name_tool"] {
            let path = try XCTUnwrap(provider.candidates(named: name).first)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        }
    }

}
