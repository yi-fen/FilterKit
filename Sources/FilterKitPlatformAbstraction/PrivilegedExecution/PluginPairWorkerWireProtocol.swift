import Foundation

/// Versioned, length-prefixed protocol carried over the inherited full-duplex AF_UNIX socket.
/// The frame limit is deliberately small because requests contain paths and metadata, never
/// plugin payload bytes (payloads remain in protected staging files).
public enum PluginPairWorkerWireProtocol {
    public static let currentVersion = 3
    public static let maximumFrameSize = 64 * 1024

    public struct RequestEnvelope: Codable, Sendable, Equatable {
        public let protocolVersion: Int
        public let requestID: UUID
        public let request: PluginPairWorkerRequest

        public init(protocolVersion: Int = PluginPairWorkerWireProtocol.currentVersion,
                    requestID: UUID = UUID(), request: PluginPairWorkerRequest) {
            self.protocolVersion = protocolVersion
            self.requestID = requestID
            self.request = request
        }
    }

    public struct ResponseEnvelope: Codable, Sendable, Equatable {
        public let protocolVersion: Int
        public let requestID: UUID
        public let succeeded: Bool
        public let result: String?
        public let errorCode: String?
        public let effectiveUID: UInt32
        public let effectiveGID: UInt32
        public let workerSigningIdentifier: String?
        public let workerSignatureInspected: Bool
        public let parentIdentityVerified: Bool
        public let parentPeerCredentialVerified: Bool
        public let parentPeerPID: Int32?
        public let parentPeerUID: UInt32?
        public let parentPeerGID: UInt32?
        public let parentPeerCodeSignatureValid: Bool
        public let parentSigningIdentifier: String?
        public let parentTeamIdentifier: String?
        public let parentRequiredEntitlementsVerified: Bool
        public let parentAdHocSigned: Bool
        public let parentCodeDirectoryHash: String?
        public let parentProcessStartTime: UInt64?
        public let workerTeamIdentifier: String?
        public let workerAdHocSigned: Bool
        public let teamIdentityMatched: Bool

        public init(protocolVersion: Int = PluginPairWorkerWireProtocol.currentVersion,
                    requestID: UUID, succeeded: Bool, result: String? = nil,
                    errorCode: String? = nil, effectiveUID: UInt32, effectiveGID: UInt32,
                    workerSigningIdentifier: String? = nil, workerSignatureInspected: Bool = false,
                    parentIdentityVerified: Bool = false, parentPeerCredentialVerified: Bool = false,
                    parentPeerPID: Int32? = nil, parentPeerUID: UInt32? = nil,
                    parentPeerGID: UInt32? = nil, parentPeerCodeSignatureValid: Bool = false,
                    parentSigningIdentifier: String? = nil, parentTeamIdentifier: String? = nil,
                    parentRequiredEntitlementsVerified: Bool = false, parentAdHocSigned: Bool = false,
                    parentCodeDirectoryHash: String? = nil, parentProcessStartTime: UInt64? = nil,
                    workerTeamIdentifier: String? = nil, workerAdHocSigned: Bool = false,
                    teamIdentityMatched: Bool = false) {
            self.protocolVersion = protocolVersion
            self.requestID = requestID
            self.succeeded = succeeded
            self.result = result
            self.errorCode = errorCode
            self.effectiveUID = effectiveUID
            self.effectiveGID = effectiveGID
            self.workerSigningIdentifier = workerSigningIdentifier
            self.workerSignatureInspected = workerSignatureInspected
            self.parentIdentityVerified = parentIdentityVerified
            self.parentPeerCredentialVerified = parentPeerCredentialVerified
            self.parentPeerPID = parentPeerPID
            self.parentPeerUID = parentPeerUID
            self.parentPeerGID = parentPeerGID
            self.parentPeerCodeSignatureValid = parentPeerCodeSignatureValid
            self.parentSigningIdentifier = parentSigningIdentifier
            self.parentTeamIdentifier = parentTeamIdentifier
            self.parentRequiredEntitlementsVerified = parentRequiredEntitlementsVerified
            self.parentAdHocSigned = parentAdHocSigned
            self.parentCodeDirectoryHash = parentCodeDirectoryHash
            self.parentProcessStartTime = parentProcessStartTime
            self.workerTeamIdentifier = workerTeamIdentifier
            self.workerAdHocSigned = workerAdHocSigned
            self.teamIdentityMatched = teamIdentityMatched
        }
    }

    public enum CodecError: Error, Sendable, Equatable {
        case frameTooLarge
        case truncatedHeader
        case invalidLength
        case truncatedPayload
        case trailingBytes
        case malformedPayload
        case protocolMismatch
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(value)
        guard !payload.isEmpty, payload.count <= maximumFrameSize else { throw CodecError.frameTooLarge }
        var frame = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public static func decode<T: Decodable>(_ type: T.Type, from frame: Data) throws -> T {
        guard frame.count >= 4 else { throw CodecError.truncatedHeader }
        let length = frame.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= maximumFrameSize else { throw CodecError.invalidLength }
        guard frame.count >= 4 + Int(length) else { throw CodecError.truncatedPayload }
        guard frame.count == 4 + Int(length) else { throw CodecError.trailingBytes }
        do { return try JSONDecoder().decode(type, from: frame.subdata(in: 4..<(4 + Int(length)))) }
        catch { throw CodecError.malformedPayload }
    }
}
