import Foundation
import FilterKitPlatformAbstraction
#if os(iOS) && canImport(FilterKitApplePrivateBridge)
import FilterKitApplePrivateBridge
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// The worker uses a connected AF_UNIX socket inherited on stdin/stdout. Darwin can expose the
// kernel peer PID for this socket; this is stronger than an anonymous pipe but is only partial
// evidence. It is not an audit token and does not prove parent Signing Identifier, Team ID, or
// entitlements. All privileged file operations remain closed until those checks are implemented.
let protocolArgument = CommandLine.arguments.dropFirst().first
guard protocolArgument == "--socket-v3" else {
    FileHandle.standardError.write(Data("FilterKitPrivilegedWorker requires --socket-v3\n".utf8))
    exit(64)
}

func readExact(_ count: Int, from handle: FileHandle) -> Data? {
    var output = Data()
    while output.count < count {
        guard let chunk = try? handle.read(upToCount: count - output.count), !chunk.isEmpty else { return nil }
        output.append(chunk)
    }
    return output
}

func writeAll(_ data: Data, to handle: FileHandle) -> Bool {
    do { try handle.write(contentsOf: data); return true } catch { return false }
}

var inputInfo = stat()
var outputInfo = stat()
guard fstat(STDIN_FILENO, &inputInfo) == 0,
      fstat(STDOUT_FILENO, &outputInfo) == 0,
      (inputInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
      (outputInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK),
      getppid() > 1 else {
    exit(77)
}

guard let header = readExact(4, from: .standardInput) else { exit(65) }
let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
guard length > 0, length <= UInt32(PluginPairWorkerWireProtocol.maximumFrameSize),
      let payload = readExact(Int(length), from: .standardInput) else { exit(65) }
var frame = header
frame.append(payload)

guard let envelope = try? PluginPairWorkerWireProtocol.decode(PluginPairWorkerWireProtocol.RequestEnvelope.self, from: frame),
      envelope.protocolVersion == PluginPairWorkerWireProtocol.currentVersion else { exit(66) }

#if os(iOS) && canImport(FilterKitApplePrivateBridge)
var inspectionStatus: Int32 = -1
var signingIdentifierPointer: UnsafeMutablePointer<CChar>?
var personaEntitled: Int32 = 0
var spawnRootEntitled: Int32 = 0
let inspectionResult = FKInspectCurrentCodeSigning(&inspectionStatus, &signingIdentifierPointer,
                                                    &personaEntitled, &spawnRootEntitled)
defer { if let signingIdentifierPointer { FKFreeBridgeCString(signingIdentifierPointer) } }
let signingIdentifier = signingIdentifierPointer.map { String(cString: $0) }
let signatureInspected = inspectionResult == 0 && inspectionStatus == 0 && !(signingIdentifier?.isEmpty ?? true)
#else
let signingIdentifier: String? = nil
let signatureInspected = false
#endif

let uid = UInt32(geteuid())
let gid = UInt32(getegid())
let isIdentityHandshake = envelope.request.operation == .handshake
let workerIdentityBaseReady = signatureInspected && uid == 0 && gid == 0

#if os(iOS) && canImport(FilterKitApplePrivateBridge)
var peerPID: Int32 = -1
var peerUID: UInt32 = UInt32.max
var peerGID: UInt32 = UInt32.max
var peerCodeSignatureValid: Int32 = 0
var peerPathPointer: UnsafeMutablePointer<CChar>?
var parentSigningIdentifierPointer: UnsafeMutablePointer<CChar>?
var parentTeamIdentifierPointer: UnsafeMutablePointer<CChar>?
var parentPersonaEntitled: Int32 = 0
var parentSpawnEntitled: Int32 = 0
var parentAdHocSignedValue: Int32 = 0
var parentCodeDirectoryHashPointer: UnsafeMutablePointer<CChar>?
var parentProcessStartTime: UInt64 = 0
let peerInspection = FKInspectLocalSocketPeer(
    STDIN_FILENO, &peerPID, &peerUID, &peerGID, &peerCodeSignatureValid, &peerPathPointer,
    &parentSigningIdentifierPointer, &parentTeamIdentifierPointer, &parentPersonaEntitled,
    &parentSpawnEntitled, &parentAdHocSignedValue, &parentCodeDirectoryHashPointer, &parentProcessStartTime
)
defer {
    if let peerPathPointer { FKFreeBridgeCString(peerPathPointer) }
    if let parentSigningIdentifierPointer { FKFreeBridgeCString(parentSigningIdentifierPointer) }
    if let parentTeamIdentifierPointer { FKFreeBridgeCString(parentTeamIdentifierPointer) }
    if let parentCodeDirectoryHashPointer { FKFreeBridgeCString(parentCodeDirectoryHashPointer) }
}
let peerPath = peerPathPointer.map { String(cString: $0) }
let parentSigningIdentifier = parentSigningIdentifierPointer.map { String(cString: $0) }
let parentTeamIdentifier = parentTeamIdentifierPointer.map { String(cString: $0) }
let parentCodeDirectoryHash = parentCodeDirectoryHashPointer.map { String(cString: $0) }
let parentRequiredEntitlementsVerified = parentPersonaEntitled == 1 && parentSpawnEntitled == 1
let workerPath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let appBundleURL = workerPath.deletingLastPathComponent().deletingLastPathComponent()
let infoURL = appBundleURL.appendingPathComponent("Info.plist")
let appInfo = (try? Data(contentsOf: infoURL)).flatMap {
    try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
}
let appExecutableName = appInfo?["CFBundleExecutable"] as? String
let appBundleIdentifier = appInfo?["CFBundleIdentifier"] as? String
let appExecutablePath = appExecutableName == "FilterKit"
    ? appBundleURL.appendingPathComponent("FilterKit").standardizedFileURL.path : nil
let peerCredentialVerified = peerInspection == 0 && PluginPairWorkerKernelPeerPolicy.evaluate(
    PluginPairWorkerKernelPeerEvidence(peerPID: peerPID, expectedParentPID: getppid(), peerUID: peerUID,
                                        peerGID: peerGID, executablePath: peerPath,
                                        expectedExecutablePath: appExecutablePath ?? "",
                                        codeSignatureValid: peerCodeSignatureValid != 0)
)

var workerCodeDirectoryIdentifierPointer: UnsafeMutablePointer<CChar>?
var workerTeamIdentifierPointer: UnsafeMutablePointer<CChar>?
var workerAdHocSignedValue: Int32 = 0
var workerCodeDirectoryHashPointer: UnsafeMutablePointer<CChar>?
let workerCodeDirectoryInspection = FKInspectCurrentCodeDirectoryIdentity(
    &workerCodeDirectoryIdentifierPointer, &workerTeamIdentifierPointer,
    &workerAdHocSignedValue, &workerCodeDirectoryHashPointer
)
defer {
    if let workerCodeDirectoryIdentifierPointer { FKFreeBridgeCString(workerCodeDirectoryIdentifierPointer) }
    if let workerTeamIdentifierPointer { FKFreeBridgeCString(workerTeamIdentifierPointer) }
    if let workerCodeDirectoryHashPointer { FKFreeBridgeCString(workerCodeDirectoryHashPointer) }
}
let workerCodeDirectoryIdentifier = workerCodeDirectoryIdentifierPointer.map { String(cString: $0) }
let workerTeamIdentifier = workerTeamIdentifierPointer.map { String(cString: $0) }
let workerCodeDirectoryHash = workerCodeDirectoryHashPointer.map { String(cString: $0) }
let workerAdHocSigned = workerAdHocSignedValue == 1
let parentAdHocSigned = parentAdHocSignedValue == 1
let workerDirectoryIdentityVerified = workerCodeDirectoryInspection == 0 &&
    workerCodeDirectoryIdentifier == signingIdentifier && workerCodeDirectoryHash?.count == 40
let workerIdentityReady = workerIdentityBaseReady && workerDirectoryIdentityVerified && uid == 0 && gid == 0
let teamIdentityMatched: Bool = {
    switch (parentTeamIdentifier, workerTeamIdentifier) {
    case let (parent?, worker?): return !parent.isEmpty && parent == worker
    case (nil, nil): return parentAdHocSigned && workerAdHocSigned
    default: return false
    }
}()
let parentIdentityVerified = peerInspection == 0 && peerCredentialVerified &&
    appBundleIdentifier == FilterKitCodeSigningIdentifiers.application &&
    parentSigningIdentifier == FilterKitCodeSigningIdentifiers.application &&
    teamIdentityMatched && parentRequiredEntitlementsVerified &&
    parentCodeDirectoryHash?.count == 40 && parentProcessStartTime > 0 &&
    workerDirectoryIdentityVerified &&
    signingIdentifier == FilterKitCodeSigningIdentifiers.privilegedWorker
#else
let peerPID: Int32 = -1
let peerUID: UInt32 = UInt32.max
let peerGID: UInt32 = UInt32.max
let peerCodeSignatureValid: Int32 = 0
let workerIdentityReady = false
let peerCredentialVerified = false
let parentSigningIdentifier: String? = nil
let parentTeamIdentifier: String? = nil
let parentRequiredEntitlementsVerified = false
let parentAdHocSigned = false
let parentCodeDirectoryHash: String? = nil
let parentProcessStartTime: UInt64 = 0
let workerTeamIdentifier: String? = nil
let workerAdHocSigned = false
let teamIdentityMatched = false
let parentIdentityVerified = false
#endif

let authenticationReady = workerIdentityReady && peerCredentialVerified && parentIdentityVerified
let succeeded = isIdentityHandshake && authenticationReady
let errorCode: String? = authenticationReady
    ? (isIdentityHandshake ? nil : "worker_operation_backend_not_connected")
    : (!workerIdentityReady ? "worker_identity_not_verified" :
       (!peerCredentialVerified ? "parent_kernel_code_identity_unavailable" : "parent_identity_policy_mismatch"))

let response = PluginPairWorkerWireProtocol.ResponseEnvelope(
    requestID: envelope.requestID,
    succeeded: succeeded,
    errorCode: errorCode,
    effectiveUID: uid,
    effectiveGID: gid,
    workerSigningIdentifier: signingIdentifier,
    workerSignatureInspected: signatureInspected,
    parentIdentityVerified: parentIdentityVerified,
    parentPeerCredentialVerified: peerCredentialVerified,
    parentPeerPID: peerPID > 0 ? peerPID : nil,
    parentPeerUID: peerUID != UInt32.max ? peerUID : nil,
    parentPeerGID: peerGID != UInt32.max ? peerGID : nil,
    parentPeerCodeSignatureValid: peerCodeSignatureValid != 0,
    parentSigningIdentifier: parentSigningIdentifier,
    parentTeamIdentifier: parentTeamIdentifier,
    parentRequiredEntitlementsVerified: parentRequiredEntitlementsVerified,
    parentAdHocSigned: parentAdHocSigned,
    parentCodeDirectoryHash: parentCodeDirectoryHash,
    parentProcessStartTime: parentProcessStartTime > 0 ? parentProcessStartTime : nil,
    workerTeamIdentifier: workerTeamIdentifier,
    workerAdHocSigned: workerAdHocSigned,
    teamIdentityMatched: teamIdentityMatched
)
if let responseFrame = try? PluginPairWorkerWireProtocol.encode(response), writeAll(responseFrame, to: .standardOutput) {
    exit(succeeded ? 0 : 78)
}
exit(74)
