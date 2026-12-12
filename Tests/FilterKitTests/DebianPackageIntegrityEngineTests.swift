import XCTest
@testable import FilterKitCore

final class DebianPackageIntegrityEngineTests: XCTestCase {
    private func arMember(_ name: String, _ payload: Data) -> Data {
        let normalizedName = name.hasSuffix("/") || name.hasPrefix("#1/") ? name : name + "/"
        let nameField = String(normalizedName.prefix(16)).padding(toLength: 16, withPad: " ", startingAt: 0)
        let mtime = "0".padding(toLength: 12, withPad: " ", startingAt: 0)
        let uid = "0".padding(toLength: 6, withPad: " ", startingAt: 0)
        let gid = "0".padding(toLength: 6, withPad: " ", startingAt: 0)
        let mode = "100644".padding(toLength: 8, withPad: " ", startingAt: 0)
        let size = String(payload.count).padding(toLength: 10, withPad: " ", startingAt: 0)
        var result = Data((nameField + mtime + uid + gid + mode + size + "`\n").utf8)
        result.append(payload)
        if payload.count % 2 == 1 { result.append(0x0A) }
        return result
    }

    private func structurallyValidDeb() -> Data {
        // The engine validates the outer container and compression signatures;
        // dpkg-deb performs full stream/control/tar validation at install time.
        let gzipHeader = Data([0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("debian-binary", Data("2.0\n".utf8)))
        data.append(arMember("control.tar.gz", gzipHeader))
        data.append(arMember("data.tar.gz", gzipHeader))
        return data
    }

    func testRecognizesStructurallyCompleteDeb() {
        let report = DebianPackageIntegrityEngine().inspectArchive(structurallyValidDeb())
        XCTAssertEqual(report.classification, .completeDeb)
        XCTAssertEqual(report.formatVersion, "2.0")
        XCTAssertEqual(Set(report.members.map(\.name)), ["debian-binary", "control.tar.gz", "data.tar.gz"])
        XCTAssertTrue(report.diagnostics.first?.contains("dpkg-deb") == true)
    }

    func testArMagicAloneIsUnknownNotComplete() {
        let report = DebianPackageIntegrityEngine().inspectArchive(Data("!<arch>\n".utf8))
        XCTAssertEqual(report.classification, .unknownDeb)
    }

    func testRejectsTruncatedMember() {
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("debian-binary", Data("2.0\n".utf8)))
        data.append(Data("control.tar/".utf8))
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .invalidDeb)
    }

    func testRejectsUnsupportedDebianBinaryVersion() {
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("debian-binary", Data("3.0\n".utf8)))
        data.append(arMember("control.tar.gz", Data([0x1F, 0x8B, 0x08] + Array(repeating: 0, count: 10))))
        data.append(arMember("data.tar.gz", Data([0x1F, 0x8B, 0x08] + Array(repeating: 0, count: 10))))
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .invalidDeb)
    }

    func testRejectsFalsePositiveWithEmptyCompressedMembers() {
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("debian-binary", Data("2.0\n".utf8)))
        data.append(arMember("control.tar.gz", Data([0x1F, 0x8B])))
        data.append(arMember("data.tar.gz", Data([0x1F, 0x8B])))
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .invalidDeb)
    }

    func testRecognizesPluginComponentsInNonDebArAsIncompletePluginDeb() {
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("Demo.dylib", Data([0xCF, 0xFA, 0xED, 0xFE])))
        data.append(arMember("Demo.plist", Data("plist".utf8)))
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .incompletePluginDeb)
    }

    func testMissingDataTarIsNotComplete() {
        var data = Data("!<arch>\n".utf8)
        data.append(arMember("debian-binary", Data("2.0\n".utf8)))
        data.append(arMember("control.tar.gz", Data([0x1F, 0x8B, 0x08] + Array(repeating: 0, count: 10))))
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .unknownDeb)
    }

    func testRejectsInvalidPadding() {
        var data = Data("!<arch>\n".utf8)
        var member = arMember("debian-binary", Data("2.0\n".utf8))
        member.append(0x00)
        data.append(member)
        XCTAssertEqual(DebianPackageIntegrityEngine().inspectArchive(data).classification, .invalidDeb)
    }

    func testInspectRejectsFilesOverConfiguredLimit() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try structurallyValidDeb().write(to: file)
        let report = try DebianPackageIntegrityEngine(maximumArchiveSize: 8).inspect(file)
        XCTAssertEqual(report.classification, .invalidDeb)
    }
}

