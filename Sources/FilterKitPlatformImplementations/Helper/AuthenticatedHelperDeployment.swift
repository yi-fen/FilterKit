import Foundation
import FilterKitPlatformAbstraction

/// Client-side guard for a FilterKit-owned privileged helper. The concrete Mach/XPC transport is
/// supplied by the jailbreak package integration; no unverified daemon is silently accepted.
public struct AuthenticatedHelperDeployment: InjectionDeploymentProviding {
    private let files: any PluginFileAccessing
    private let helper: any FilterKitHelperClient
    private let expectedSigningIdentifier: String
    private let expectedTeamIdentifier: String?
    private let protocolVersion: Int

    public init(files: any PluginFileAccessing, helper: any FilterKitHelperClient,
                expectedSigningIdentifier: String, expectedTeamIdentifier: String?, protocolVersion: Int = 1) {
        self.files = files; self.helper = helper; self.expectedSigningIdentifier = expectedSigningIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier; self.protocolVersion = protocolVersion
    }

    public func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String {
        let identity = try await helper.handshake()
        guard identity.protocolVersion == protocolVersion,
              identity.signingIdentifier == expectedSigningIdentifier,
              identity.signingTeamIdentifier == expectedTeamIdentifier,
              identity.effectiveUID == 0, identity.transportPeerVerified else { throw HelperDeploymentError.untrustedHelper }
        let filename = dylib.lastPathComponent
        guard filename.hasSuffix(".dylib"), !filename.contains("/") else { throw HelperDeploymentError.invalidFilename }
        let opened = try files.openReadOnlyRegularFile(dylib)
        defer { files.closeFileDescriptor(opened.descriptor) }
        let request = HelperDeploymentRequest(dylibFileDescriptor: opened.descriptor,
                                              dylibByteCount: opened.byteCount,
                                              dylibFilename: filename, filterData: filterData,
                                              targetBundleIdentifier: targetBundleIdentifier)
        let receipt = try await helper.deploy(request: request)
        let expectedDylib = filename
        let expectedPlist = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent + ".plist"
        let paths = receipt.deployedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let dylibPath = paths.first { $0.lastPathComponent == expectedDylib }
        let plistPath = paths.first { $0.lastPathComponent == expectedPlist }
        guard receipt.transactionID == request.transactionID, receipt.verified,
              !receipt.manifestIdentifier.isEmpty, paths.count == 2,
              let dylibPath, let plistPath,
              dylibPath.deletingLastPathComponent() == plistPath.deletingLastPathComponent() else {
            throw HelperDeploymentError.invalidReceipt
        }
        return "Helper verified atomic deployment: \(receipt.manifestIdentifier)"
    }
}

public enum HelperDeploymentError: Error, Sendable { case untrustedHelper, invalidFilename, invalidReceipt }
