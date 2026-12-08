import Foundation
import FilterKitPlatformAbstraction
import FilterKitZipSupport
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum PluginArchiveError: Error, Sendable, Equatable {
    case invalidZIP, unsupportedZIPFeature, unsafeEntry, unexpectedEntry, duplicateEntry
    case missingDylib, multipleDylibs, mismatchedPair, oversizedEntry, corruptEntry
}

/// Strict flat-file ZIP reader. Central-directory metadata is bounded in memory; payload bytes are
/// streamed from the archive directly to an isolated temporary disk workspace in 64 KiB chunks.
public struct SafePluginArchiveReader: PluginArchiveReading {
    private let maximumArchiveBytes: UInt64 = 64 * 1024 * 1024
    private let maximumEntryBytes: UInt64 = 48 * 1024 * 1024
    private let maximumTotalUncompressedBytes: UInt64 = 128 * 1024 * 1024
    private let maximumCentralDirectoryBytes: UInt64 = 2 * 1024 * 1024
    private let maximumPlistBytes: UInt64 = 1 * 1024 * 1024
    public init() {}

    private struct Entry {
        let name: String; let flags: UInt16; let method: UInt16
        let compressed: UInt64; let uncompressed: UInt64; let crc: UInt32; let localOffset: UInt64
        let creatorOS: UInt16; let externalAttributes: UInt32
    }

    public func stagePluginArchives(_ url: URL) throws -> [StagedPluginArchivePayload] {
        // Files-app/document-provider URLs may require a security-scoped read grant.
        // Read the selected archive in place; never duplicate the ZIP into another temp file.
        #if canImport(Darwin)
        let didStartSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if didStartSecurityScope { url.stopAccessingSecurityScopedResource() } }
        #endif
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw PluginArchiveError.invalidZIP }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let fileSize = values.fileSize, fileSize >= 0 else { throw PluginArchiveError.invalidZIP }
        let archiveSize = UInt64(fileSize)
        guard archiveSize >= 22, archiveSize <= maximumArchiveBytes else { throw PluginArchiveError.invalidZIP }
        let tailLength = Int(min(archiveSize, 65_557))
        try input.seek(toOffset: archiveSize - UInt64(tailLength))
        let tail = try input.read(upToCount: tailLength) ?? Data()
        guard let relativeEOCD = findEOCD(tail),
              relativeEOCD + 22 + Int(u16(tail, relativeEOCD + 20)) == tail.count else { throw PluginArchiveError.invalidZIP }
        let eocdOffset = archiveSize - UInt64(tailLength) + UInt64(relativeEOCD)
        guard u16(tail, relativeEOCD + 4) == 0, u16(tail, relativeEOCD + 6) == 0,
              u16(tail, relativeEOCD + 8) == u16(tail, relativeEOCD + 10) else { throw PluginArchiveError.invalidZIP }
        let count = Int(u16(tail, relativeEOCD + 10))
        let centralSize = UInt64(u32(tail, relativeEOCD + 12))
        let centralOffset = UInt64(u32(tail, relativeEOCD + 16))
        guard count > 0, count <= 256, centralSize <= maximumCentralDirectoryBytes,
              centralOffset <= eocdOffset, centralSize <= eocdOffset - centralOffset else { throw PluginArchiveError.unexpectedEntry }
        try input.seek(toOffset: centralOffset)
        let central = try input.read(upToCount: Int(centralSize)) ?? Data()
        guard central.count == Int(centralSize) else { throw PluginArchiveError.invalidZIP }

        var entries: [Entry] = []; var cursor = 0; var total: UInt64 = 0; var names = Set<String>()
        for _ in 0..<count {
            guard cursor + 46 <= central.count, u32(central, cursor) == 0x02014b50 else { throw PluginArchiveError.invalidZIP }
            let creator = u16(central, cursor + 4), flags = u16(central, cursor + 8), method = u16(central, cursor + 10)
            let compressed = UInt64(u32(central, cursor + 20)), uncompressed = UInt64(u32(central, cursor + 24))
            let nameLength = Int(u16(central, cursor + 28)), extraLength = Int(u16(central, cursor + 30)), commentLength = Int(u16(central, cursor + 32))
            let localOffset = UInt64(u32(central, cursor + 42)), crc = u32(central, cursor + 16)
            let external = u32(central, cursor + 38)
            let end = cursor + 46 + nameLength + extraLength + commentLength
            guard end <= central.count else { throw PluginArchiveError.invalidZIP }
            let nameData = central.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
            guard let name = String(data: nameData, encoding: .utf8), !name.isEmpty,
                  !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else { throw PluginArchiveError.unsafeEntry }
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard ext == "dylib" || ext == "plist" else { throw PluginArchiveError.unexpectedEntry }
            guard names.insert(name).inserted else { throw PluginArchiveError.duplicateEntry }
            let creatorOS = creator >> 8
            let unixMode = creatorOS == 3 ? (external >> 16) & 0xF000 : 0
            guard unixMode != 0xA000, (external & 0x10) == 0 else { throw PluginArchiveError.unsafeEntry }
            guard flags & 0x1 == 0, flags & 0x8 == 0, method == 0 || method == 8 else { throw PluginArchiveError.unsupportedZIPFeature }
            guard compressed <= maximumEntryBytes, uncompressed <= maximumEntryBytes,
                  total <= maximumTotalUncompressedBytes - uncompressed else { throw PluginArchiveError.oversizedEntry }
            total += uncompressed
            entries.append(Entry(name: name, flags: flags, method: method, compressed: compressed,
                uncompressed: uncompressed, crc: crc, localOffset: localOffset, creatorOS: creatorOS, externalAttributes: external))
            cursor = end
        }
        guard cursor == central.count else { throw PluginArchiveError.invalidZIP }
        let dylibs = entries.filter { URL(fileURLWithPath: $0.name).pathExtension.lowercased() == "dylib" }.sorted { $0.name < $1.name }
        guard !dylibs.isEmpty else { throw PluginArchiveError.missingDylib }
        var usedPlists = Set<String>(); var normalized = Set<String>()
        for dylib in dylibs {
            guard normalized.insert(dylib.name.lowercased()).inserted else { throw PluginArchiveError.duplicateEntry }
            let base = URL(fileURLWithPath: dylib.name).deletingPathExtension().lastPathComponent
            if entries.contains(where: { $0.name == base + ".plist" }) { usedPlists.insert(base + ".plist") }
        }
        let allPlists = Set(entries.filter { URL(fileURLWithPath: $0.name).pathExtension.lowercased() == "plist" }.map(\.name))
        guard allPlists == usedPlists else { throw PluginArchiveError.mismatchedPair }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FilterKitImport", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let inputFD = input.fileDescriptor
        do {
            var stagedByName: [String: URL] = [:]
            for entry in entries {
                if URL(fileURLWithPath: entry.name).pathExtension.lowercased() == "plist", entry.uncompressed > maximumPlistBytes {
                    throw PluginArchiveError.oversizedEntry
                }
                let localHeader = try readAt(input, offset: entry.localOffset, count: 30)
                guard u32(localHeader, 0) == 0x04034b50, u16(localHeader, 6) == entry.flags, u16(localHeader, 8) == entry.method else {
                    throw PluginArchiveError.invalidZIP
                }
                let localNameLength = Int(u16(localHeader, 26)), localExtraLength = Int(u16(localHeader, 28))
                guard localNameLength == entry.name.utf8.count else { throw PluginArchiveError.invalidZIP }
                let localName = try readAt(input, offset: entry.localOffset + 30, count: localNameLength)
                guard localName == Data(entry.name.utf8) else { throw PluginArchiveError.invalidZIP }
                let dataOffset = entry.localOffset + 30 + UInt64(localNameLength + localExtraLength)
                guard dataOffset <= centralOffset, entry.compressed <= centralOffset - dataOffset else { throw PluginArchiveError.invalidZIP }
                let destination = workspace.appendingPathComponent(entry.name)
                guard FileManager.default.createFile(atPath: destination.path, contents: nil),
                      let output = try? FileHandle(forWritingTo: destination) else { throw PluginArchiveError.corruptEntry }
                let status = fk_extract_zip_entry(inputFD, dataOffset, entry.compressed, output.fileDescriptor,
                                                  entry.uncompressed, entry.crc, Int32(entry.method))
                try? output.close()
                guard status == 0 else { throw PluginArchiveError.corruptEntry }
                stagedByName[entry.name] = destination
            }
            return dylibs.map { dylib in
                let base = URL(fileURLWithPath: dylib.name).deletingPathExtension().lastPathComponent
                let plistName = base + ".plist", plistURL = stagedByName[plistName]
                return StagedPluginArchivePayload(workspaceURL: workspace, dylibFilename: dylib.name,
                    dylibURL: stagedByName[dylib.name]!, plistFilename: plistURL == nil ? nil : plistName, plistURL: plistURL)
            }
        } catch { try? FileManager.default.removeItem(at: workspace); throw error }
    }

    public func readPluginArchive(_ url: URL) throws -> PluginArchivePayload {
        let payloads = try readPluginArchives(url)
        guard payloads.count == 1, let first = payloads.first else { throw PluginArchiveError.multipleDylibs }
        return first
    }
    public func readPluginArchives(_ url: URL) throws -> [PluginArchivePayload] {
        let staged = try stagePluginArchives(url)
        defer { if let workspace = staged.first?.workspaceURL { try? FileManager.default.removeItem(at: workspace) } }
        return try staged.map { item in
            let dylib = try Data(contentsOf: item.dylibURL, options: [.mappedIfSafe])
            let plist = try item.plistURL.map { try Data(contentsOf: $0, options: [.mappedIfSafe]) }
            return PluginArchivePayload(dylibFilename: item.dylibFilename, dylibData: dylib, plistFilename: item.plistFilename, plistData: plist)
        }
    }

    private func readAt(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw PluginArchiveError.invalidZIP }
        return data
    }
    private func findEOCD(_ data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for index in stride(from: data.count - 22, through: 0, by: -1) where u32(data, index) == 0x06054b50 { return index }
        return nil
    }
    private func u16(_ data: Data, _ i: Int) -> UInt16 { UInt16(data[i]) | UInt16(data[i + 1]) << 8 }
    private func u32(_ data: Data, _ i: Int) -> UInt32 { UInt32(u16(data, i)) | UInt32(u16(data, i + 2)) << 16 }
}
