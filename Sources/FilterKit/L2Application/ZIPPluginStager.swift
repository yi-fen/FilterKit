import Foundation
import FKZipSupport
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct StagedZIPPluginComponent: Sendable {
    public let dylibURL: URL
    public let plistURL: URL?
}

public struct StagedZIPPlugin: Sendable {
    public let workspaceURL: URL
    public let dylibURL: URL
    public let plistURL: URL?
    public let components: [StagedZIPPluginComponent]
}

/// Flat ZIP reader for one plugin pair. It rejects paths, links, encrypted/data-descriptor
/// entries and unexpected files; only stored/deflated dylib and plist payloads are accepted.
public struct ZIPPluginStager {
    private struct Entry {
        let name: String; let flags: UInt16; let method: UInt16
        let compressed: UInt64; let uncompressed: UInt64; let crc: UInt32; let localOffset: UInt64
        let creatorOS: UInt16; let externalAttributes: UInt32
    }
    public init() {}

    public func stage(_ url: URL) throws -> StagedZIPPlugin {
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let fileSize = values.fileSize, fileSize >= 22, fileSize <= 64 * 1024 * 1024 else {
            throw PluginInstallError.unsupportedInput
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let archiveSize = UInt64(fileSize)
        let tailLength = Int(min(archiveSize, 65_557))
        try input.seek(toOffset: archiveSize - UInt64(tailLength))
        let tail = try input.read(upToCount: tailLength) ?? Data()
        guard let eocd = findEOCD(tail), eocd + 22 + Int(u16(tail, eocd + 20)) == tail.count,
              u16(tail, eocd + 4) == 0, u16(tail, eocd + 6) == 0,
              u16(tail, eocd + 8) == u16(tail, eocd + 10) else { throw PluginInstallError.unsupportedInput }
        let eocdOffset = archiveSize - UInt64(tailLength) + UInt64(eocd)
        let count = Int(u16(tail, eocd + 10)), centralSize = UInt64(u32(tail, eocd + 12)), centralOffset = UInt64(u32(tail, eocd + 16))
        guard count > 0, count <= 64, centralSize <= 2 * 1024 * 1024,
              centralOffset <= eocdOffset, centralSize <= eocdOffset - centralOffset else { throw PluginInstallError.unsupportedInput }
        let central = try readAt(input, offset: centralOffset, count: Int(centralSize))
        var entries: [Entry] = []; var cursor = 0; var total: UInt64 = 0; var names = Set<String>()
        for _ in 0..<count {
            guard cursor + 46 <= central.count, u32(central, cursor) == 0x02014b50 else { throw PluginInstallError.unsupportedInput }
            let creator = u16(central, cursor + 4), flags = u16(central, cursor + 8), method = u16(central, cursor + 10)
            let compressed = UInt64(u32(central, cursor + 20)), uncompressed = UInt64(u32(central, cursor + 24))
            let nameLength = Int(u16(central, cursor + 28)), extraLength = Int(u16(central, cursor + 30)), commentLength = Int(u16(central, cursor + 32))
            let localOffset = UInt64(u32(central, cursor + 42)), crc = u32(central, cursor + 16), external = u32(central, cursor + 38)
            let end = cursor + 46 + nameLength + extraLength + commentLength
            guard end <= central.count,
                  let name = String(data: central.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength)), encoding: .utf8),
                  !name.isEmpty, !name.contains("/"), !name.contains("\\"), name != ".", name != "..",
                  names.insert(name).inserted else { throw PluginInstallError.unsupportedInput }
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard ext == "dylib" || ext == "plist", flags & 0x1 == 0, flags & 0x8 == 0,
                  method == 0 || method == 8, compressed <= 48 * 1024 * 1024,
                  uncompressed <= 48 * 1024 * 1024, total <= 128 * 1024 * 1024 - uncompressed else {
                throw PluginInstallError.unsupportedInput
            }
            let unixMode = (creator >> 8) == 3 ? (external >> 16) & 0xF000 : 0
            guard unixMode != 0xA000, (external & 0x10) == 0 else { throw PluginInstallError.unsupportedInput }
            total += uncompressed
            entries.append(Entry(name: name, flags: flags, method: method, compressed: compressed, uncompressed: uncompressed,
                                 crc: crc, localOffset: localOffset, creatorOS: creator >> 8, externalAttributes: external))
            cursor = end
        }
        guard cursor == central.count else { throw PluginInstallError.unsupportedInput }
        let dylibs = entries.filter { $0.name.lowercased().hasSuffix(".dylib") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let allPlists = entries.filter { $0.name.lowercased().hasSuffix(".plist") }
        guard !dylibs.isEmpty, dylibs.count <= 32 else { throw PluginInstallError.unsupportedInput }
        var paired: [(Entry, Entry?)] = []
        var usedPlists = Set<String>()
        for dylib in dylibs {
            let base = URL(fileURLWithPath: dylib.name).deletingPathExtension().lastPathComponent
            let plist = allPlists.first { URL(fileURLWithPath: $0.name).deletingPathExtension().lastPathComponent == base }
            if let plist { usedPlists.insert(plist.name) }
            paired.append((dylib, plist))
        }
        // Every supplied plist must have a same-basename dylib; do not guess pairs.
        guard usedPlists.count == allPlists.count else { throw PluginInstallError.unsupportedInput }

        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("FilterKit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            var extracted: [String: URL] = [:]
            let entriesToExtract = paired.flatMap { pair in [pair.0] + (pair.1.map { [$0] } ?? []) }
            for entry in entriesToExtract {
                let header = try readAt(input, offset: entry.localOffset, count: 30)
                guard u32(header, 0) == 0x04034b50, u16(header, 6) == entry.flags, u16(header, 8) == entry.method else { throw PluginInstallError.unsupportedInput }
                let nameLength = Int(u16(header, 26)), extraLength = Int(u16(header, 28))
                let localName = try readAt(input, offset: entry.localOffset + 30, count: nameLength)
                guard localName == Data(entry.name.utf8) else { throw PluginInstallError.unsupportedInput }
                let dataOffset = entry.localOffset + 30 + UInt64(nameLength + extraLength)
                guard dataOffset <= centralOffset, entry.compressed <= centralOffset - dataOffset else { throw PluginInstallError.unsupportedInput }
                let destination = workspace.appendingPathComponent(entry.name)
                guard FileManager.default.createFile(atPath: destination.path, contents: nil), let output = try? FileHandle(forWritingTo: destination) else { throw PluginInstallError.unsupportedInput }
                let status = fk_extract_zip_entry(input.fileDescriptor, dataOffset, entry.compressed, output.fileDescriptor, entry.uncompressed, entry.crc, Int32(entry.method))
                try? output.close()
                guard status == 0 else { throw PluginInstallError.unsupportedInput }
                extracted[entry.name] = destination
            }
            let components = try paired.map { dylibEntry, plistEntry -> StagedZIPPluginComponent in
                guard let dylibURL = extracted[dylibEntry.name] else { throw PluginInstallError.unsupportedInput }
                return StagedZIPPluginComponent(dylibURL: dylibURL,
                    plistURL: plistEntry.flatMap { extracted[$0.name] })
            }
            guard let first = components.first else { throw PluginInstallError.unsupportedInput }
            return StagedZIPPlugin(workspaceURL: workspace, dylibURL: first.dylibURL,
                plistURL: first.plistURL, components: components)
        } catch { try? FileManager.default.removeItem(at: workspace); throw error }
    }

    private func readAt(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw PluginInstallError.unsupportedInput }
        return data
    }
    private func findEOCD(_ data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for i in stride(from: data.count - 22, through: 0, by: -1) where u32(data, i) == 0x06054b50 { return i }
        return nil
    }
    private func u16(_ d: Data, _ i: Int) -> UInt16 { UInt16(d[i]) | UInt16(d[i + 1]) << 8 }
    private func u32(_ d: Data, _ i: Int) -> UInt32 { UInt32(u16(d, i)) | UInt32(u16(d, i + 2)) << 16 }
}
