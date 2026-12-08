import XCTest
import FilterKitPlatformAbstraction

final class PluginPairWorkerWireProtocolTests: XCTestCase {
    private func request() -> PluginPairWorkerRequest {
        PluginPairWorkerRequest(
            transactionID: UUID(), operation: .preparePair, environment: "rootless",
            deploymentRoot: "/var/jb", dylibFilename: "Example.dylib", plistFilename: "Example.plist",
            stagedDylibPath: "/var/mobile/tmp/a.dylib", stagedPlistPath: "/var/mobile/tmp/a.plist",
            destinationDirectory: "/var/jb/usr/lib/TweakInject"
        )
    }

    func testRequestFrameRoundTripsWithLengthPrefix() throws {
        let envelope = PluginPairWorkerWireProtocol.RequestEnvelope(request: request())
        let frame = try PluginPairWorkerWireProtocol.encode(envelope)
        let decoded = try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: frame
        )
        XCTAssertEqual(decoded, envelope)
        XCTAssertEqual(Int(frame[0]) << 24 | Int(frame[1]) << 16 | Int(frame[2]) << 8 | Int(frame[3]), frame.count - 4)
    }

    func testResponseFrameRoundTripsAndCarriesEffectiveIdentity() throws {
        let response = PluginPairWorkerWireProtocol.ResponseEnvelope(
            requestID: UUID(), succeeded: false,
            errorCode: "parent_identity_verification_unavailable", effectiveUID: 0, effectiveGID: 0,
            workerSigningIdentifier: "com.filterkit.app", workerSignatureInspected: true,
            parentIdentityVerified: false, parentPeerCredentialVerified: true,
            parentPeerPID: 123, parentPeerUID: 501, parentPeerGID: 501,
            parentPeerCodeSignatureValid: true,
            parentSigningIdentifier: "com.filterkit.app",
            parentTeamIdentifier: nil,
            parentRequiredEntitlementsVerified: false,
            parentAdHocSigned: true,
            parentCodeDirectoryHash: String(repeating: "a", count: 40),
            parentProcessStartTime: 12345,
            workerTeamIdentifier: nil,
            workerAdHocSigned: true,
            teamIdentityMatched: false
        )
        let frame = try PluginPairWorkerWireProtocol.encode(response)
        let decoded = try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.ResponseEnvelope.self, from: frame
        )
        XCTAssertEqual(decoded, response)
        XCTAssertFalse(decoded.parentIdentityVerified, "Kernel peer credentials are not full parent code-signing identity")
        XCTAssertTrue(decoded.parentPeerCredentialVerified)
        XCTAssertEqual(decoded.parentPeerPID, 123)
        XCTAssertEqual(PluginPairWorkerWireProtocol.currentVersion, 3)
    }

    func testDecoderRejectsTruncatedHeaderAndPayload() throws {
        XCTAssertThrowsError(try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: Data([0, 0, 0])
        )) { XCTAssertEqual($0 as? PluginPairWorkerWireProtocol.CodecError, .truncatedHeader) }
        XCTAssertThrowsError(try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: Data([0, 0, 0, 5, 1])
        )) { XCTAssertEqual($0 as? PluginPairWorkerWireProtocol.CodecError, .truncatedPayload) }
    }

    func testDecoderRejectsOversizeAndTrailingData() throws {
        let oversized = Data([0, 1, 0, 1])
        XCTAssertThrowsError(try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: oversized
        )) { XCTAssertEqual($0 as? PluginPairWorkerWireProtocol.CodecError, .invalidLength) }

        let valid = try PluginPairWorkerWireProtocol.encode(PluginPairWorkerWireProtocol.RequestEnvelope(request: request()))
        var trailing = valid
        trailing.append(0)
        XCTAssertThrowsError(try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: trailing
        )) { XCTAssertEqual($0 as? PluginPairWorkerWireProtocol.CodecError, .trailingBytes) }
    }

    func testCodecRejectsPayloadLargerThanProtocolLimit() {
        struct LargePayload: Encodable { let value: String }
        XCTAssertThrowsError(try PluginPairWorkerWireProtocol.encode(LargePayload(value: String(repeating: "x", count: 70_000))))
    }
}
