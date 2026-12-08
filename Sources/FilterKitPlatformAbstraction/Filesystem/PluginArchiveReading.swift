import Foundation

public struct PluginArchivePayload: Sendable, Equatable {
    public let dylibFilename: String
    public let dylibData: Data
    public let plistFilename: String?
    public let plistData: Data?
    public init(dylibFilename: String, dylibData: Data, plistFilename: String?, plistData: Data?) {
        self.dylibFilename = dylibFilename; self.dylibData = dylibData
        self.plistFilename = plistFilename; self.plistData = plistData
    }
}

/// File-backed payloads keep large Mach-O data out of process memory after extraction.
public struct StagedPluginArchivePayload: Sendable, Equatable {
    public let workspaceURL: URL
    public let dylibFilename: String
    public let dylibURL: URL
    public let plistFilename: String?
    public let plistURL: URL?
    public init(workspaceURL: URL, dylibFilename: String, dylibURL: URL, plistFilename: String?, plistURL: URL?) {
        self.workspaceURL = workspaceURL; self.dylibFilename = dylibFilename; self.dylibURL = dylibURL
        self.plistFilename = plistFilename; self.plistURL = plistURL
    }
}

public protocol PluginArchiveReading: Sendable {
    func readPluginArchive(_ url: URL) throws -> PluginArchivePayload
    func readPluginArchives(_ url: URL) throws -> [PluginArchivePayload]
    func stagePluginArchives(_ url: URL) throws -> [StagedPluginArchivePayload]
}

public extension PluginArchiveReading {
    func readPluginArchives(_ url: URL) throws -> [PluginArchivePayload] { [try readPluginArchive(url)] }
    /// Compatibility fallback for test doubles and alternate readers. Production ZIP reader overrides
    /// this method with bounded-memory streaming extraction.
    func stagePluginArchives(_ url: URL) throws -> [StagedPluginArchivePayload] {
        let payloads = try readPluginArchives(url)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FilterKitImport", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            return try payloads.map { payload in
                let dylib = workspace.appendingPathComponent(payload.dylibFilename)
                try payload.dylibData.write(to: dylib, options: .atomic)
                var plistURL: URL?
                if let data = payload.plistData, let name = payload.plistFilename {
                    let destination = workspace.appendingPathComponent(name)
                    try data.write(to: destination, options: .atomic); plistURL = destination
                }
                return StagedPluginArchivePayload(workspaceURL: workspace, dylibFilename: payload.dylibFilename,
                    dylibURL: dylib, plistFilename: payload.plistFilename, plistURL: plistURL)
            }
        } catch { try? FileManager.default.removeItem(at: workspace); throw error }
    }
}
