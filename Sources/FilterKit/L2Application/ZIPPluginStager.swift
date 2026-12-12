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

/// Reads ordinary ZIP archives produced by common desktop and mobile archivers.
/// Only dylib/plist payloads are extracted; documentation, images, metadata and
/// directory entries are ignored. Central-directory sizes make data-descriptor
/// archives safe to read without trusting local-header size fields.
public struct ZIPPluginStager {
    private struct Entry {
        let name: String
        let rawName: Data
        let flags: UInt16
        let method: UInt16
        let compressed: UInt64
        let uncompressed: UInt64
        let crc: UInt32
        let localOffset: UInt64
        let creatorOS: UInt16
        let externalAttributes: UInt32

        var pathComponents: [String] { name.split(separator: "/").map(String.init) }
        var fileName: String { pathComponents.last ?? name }
        var directory: String { pathComponents.dropLast().joined(separator: "/") }
        var stem: String { URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent }
        var fileExtension: String { URL(fileURLWithPath: fileName).pathExtension.lowercased() }
        var isDirectory: Bool { name.hasSuffix("/") }
        var unixMode: UInt32 { (creatorOS == 3 || creatorOS == 19) ? (externalAttributes >> 16) & 0xF000 : 0 }
    }

    private let maximumArchiveSize = 256 * 1024 * 1024
    private let maximumEntrySize: UInt64 = 128 * 1024 * 1024
    private let maximumExpandedSize: UInt64 = 512 * 1024 * 1024
    private let maximumEntryCount = 512
    private let maximumPluginCount = 64

    public init() {}

    public func stage(_ url: URL) throws -> StagedZIPPlugin {
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif

        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let fileSize = values.fileSize, fileSize >= 22, fileSize <= maximumArchiveSize else {
            throw PluginInstallError.unsupportedInput
        }

        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let archiveSize = UInt64(fileSize)
        let tailLength = Int(min(archiveSize, 65_557))
        let tail = try readAt(input, offset: archiveSize - UInt64(tailLength), count: tailLength)
        guard let eocd = findEOCD(tail), eocd + 22 + Int(u16(tail, eocd + 20)) == tail.count,
              u16(tail, eocd + 4) == 0, u16(tail, eocd + 6) == 0,
              u16(tail, eocd + 8) == u16(tail, eocd + 10) else {
            throw PluginInstallError.unsupportedInput
        }

        let eocdOffset = archiveSize - UInt64(tailLength) + UInt64(eocd)
        let count = Int(u16(tail, eocd + 10))
        let centralSize = UInt64(u32(tail, eocd + 12))
        let centralOffset = UInt64(u32(tail, eocd + 16))
        guard count > 0, count <= maximumEntryCount,
              centralSize <= 4 * 1024 * 1024,
              centralOffset <= eocdOffset, centralSize <= eocdOffset - centralOffset else {
            throw PluginInstallError.unsupportedInput
        }

        let central = try readAt(input, offset: centralOffset, count: Int(centralSize))
        var entries: [Entry] = []
        var cursor = 0
        var totalExpanded: UInt64 = 0
        var names = Set<String>()

        for _ in 0..<count {
            guard cursor + 46 <= central.count, u32(central, cursor) == 0x02014b50 else {
                throw PluginInstallError.unsupportedInput
            }
            let creatorVersion = u16(central, cursor + 4)
            let flags = u16(central, cursor + 8)
            let method = u16(central, cursor + 10)
            let crc = u32(central, cursor + 16)
            let compressed32 = u32(central, cursor + 20)
            let uncompressed32 = u32(central, cursor + 24)
            let nameLength = Int(u16(central, cursor + 28))
            let extraLength = Int(u16(central, cursor + 30))
            let commentLength = Int(u16(central, cursor + 32))
            let diskStart = u16(central, cursor + 34)
            let external = u32(central, cursor + 38)
            let localOffset32 = u32(central, cursor + 42)
            let end = cursor + 46 + nameLength + extraLength + commentLength
            guard end <= central.count, diskStart == 0,
                  compressed32 != UInt32.max, uncompressed32 != UInt32.max, localOffset32 != UInt32.max else {
                // ZIP64/multi-disk archives are not silently misread as classic ZIP.
                throw PluginInstallError.unsupportedInput
            }

            let rawName = central.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
            guard let name = decodeName(rawName, utf8Flag: flags & 0x0800 != 0),
                  let safeName = normalizedArchiveName(name), names.insert(safeName.lowercased()).inserted else {
                throw PluginInstallError.unsupportedInput
            }
            let entry = Entry(name: safeName, rawName: rawName, flags: flags, method: method,
                              compressed: UInt64(compressed32), uncompressed: UInt64(uncompressed32),
                              crc: crc, localOffset: UInt64(localOffset32),
                              creatorOS: creatorVersion >> 8, externalAttributes: external)

            // Finder resource forks and macOS metadata are never plugin payloads.
            let isMacMetadata = entry.pathComponents.contains { $0 == "__MACOSX" }
                || entry.fileName.hasPrefix("._") || entry.fileName == ".DS_Store"
            // Non-plugin content is deliberately ignored. It is not extracted and
            // therefore cannot overwrite files or trigger deployment side effects.
            if !entry.isDirectory && !isMacMetadata
                && (entry.fileExtension == "dylib" || entry.fileExtension == "plist") {
                guard entry.unixMode != 0xA000, entry.unixMode == 0 || entry.unixMode == 0x8000,
                      flags & (0x0001 | 0x0040 | 0x2000) == 0,
                      method == 0 || method == 8,
                      entry.compressed <= maximumEntrySize,
                      entry.uncompressed > 0, entry.uncompressed <= maximumEntrySize,
                      totalExpanded <= maximumExpandedSize - entry.uncompressed else {
                    throw PluginInstallError.unsupportedInput
                }
                totalExpanded += entry.uncompressed
                entries.append(entry)
            }
            cursor = end
        }
        guard cursor == central.count else { throw PluginInstallError.unsupportedInput }

        let dylibs = entries.filter { $0.fileExtension == "dylib" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let plists = entries.filter { $0.fileExtension == "plist" }
        guard !dylibs.isEmpty, dylibs.count <= maximumPluginCount else { throw PluginInstallError.unsupportedInput }

        // The final ElleKit injection directory is flat. Reject basename collisions
        // rather than allowing two nested ZIP files to overwrite one another.
        let dylibBasenames = dylibs.map { $0.fileName.lowercased() }
        guard Set(dylibBasenames).count == dylibBasenames.count else {
            throw PluginInstallError.commandFailed("ZIP 内存在同名 dylib，无法安全部署：请先区分文件名")
        }

        var pairs: [(Entry, Entry?)] = []
        for dylib in dylibs {
            let sameDirectory = plists.filter { $0.directory == dylib.directory && $0.stem == dylib.stem }
            let candidates = sameDirectory.isEmpty ? plists.filter { $0.stem == dylib.stem } : sameDirectory
            guard candidates.count <= 1 else {
                throw PluginInstallError.commandFailed("ZIP 内插件 plist 配对不明确：\(dylib.name)")
            }
            let plist = candidates.first
            pairs.append((dylib, plist))
        }
        // Orphan plist files are ignored. They are not independently deployable.

        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKit-ZIP-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            try Data("FilterKit Authorized Workspace v1\\n".utf8)
                .write(to: workspace.appendingPathComponent(".filterkit-workspace"), options: [.atomic])
            var extracted: [String: URL] = [:]
            for (dylib, plist) in pairs {
                for entry in [dylib] + (plist.map { [$0] } ?? []) {
                    let localHeader = try readAt(input, offset: entry.localOffset, count: 30)
                    guard u32(localHeader, 0) == 0x04034b50,
                          u16(localHeader, 6) == entry.flags,
                          u16(localHeader, 8) == entry.method else {
                        throw PluginInstallError.unsupportedInput
                    }
                    let localNameLength = Int(u16(localHeader, 26))
                    let localExtraLength = Int(u16(localHeader, 28))
                    let localName = try readAt(input, offset: entry.localOffset + 30, count: localNameLength)
                    guard localName == entry.rawName else { throw PluginInstallError.unsupportedInput }
                    let dataOffset = entry.localOffset + 30 + UInt64(localNameLength + localExtraLength)
                    guard dataOffset <= centralOffset,
                          entry.compressed <= centralOffset - dataOffset else { throw PluginInstallError.unsupportedInput }

                    let destination = entry.pathComponents.reduce(workspace) {
                        $0.appendingPathComponent($1, isDirectory: false)
                    }
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard FileManager.default.createFile(atPath: destination.path, contents: nil),
                          let output = try? FileHandle(forWritingTo: destination) else {
                        throw PluginInstallError.unsupportedInput
                    }
                    let status = fk_extract_zip_entry(input.fileDescriptor, dataOffset,
                        entry.compressed, output.fileDescriptor, entry.uncompressed,
                        entry.crc, Int32(entry.method))
                    try? output.close()
                    guard status == 0 else { throw PluginInstallError.unsupportedInput }
                    extracted[entry.name] = destination
                }
            }

            let components = try pairs.map { dylibEntry, plistEntry -> StagedZIPPluginComponent in
                guard let dylibURL = extracted[dylibEntry.name] else { throw PluginInstallError.unsupportedInput }
                return StagedZIPPluginComponent(dylibURL: dylibURL,
                    plistURL: plistEntry.flatMap { extracted[$0.name] })
            }
            guard let first = components.first else { throw PluginInstallError.unsupportedInput }
            return StagedZIPPlugin(workspaceURL: workspace, dylibURL: first.dylibURL,
                                   plistURL: first.plistURL, components: components)
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    private func decodeName(_ data: Data, utf8Flag: Bool) -> String? {
        if let value = String(data: data, encoding: .utf8) { return value }
        return utf8Flag ? nil : String(data: data, encoding: .isoLatin1)
    }

    private func normalizedArchiveName(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.hasPrefix("\\"), !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        let isDirectory = raw.hasSuffix("/")
        let trimmed = isDirectory ? String(raw.dropLast()) : raw
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return components.joined(separator: "/") + (isDirectory ? "/" : "")
    }

    private func readAt(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw PluginInstallError.unsupportedInput }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw PluginInstallError.unsupportedInput }
        return data
    }

    private func findEOCD(_ data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for index in stride(from: data.count - 22, through: 0, by: -1)
        where u32(data, index) == 0x06054b50 { return index }
        return nil
    }

    private func u16(_ data: Data, _ index: Int) -> UInt16 {
        UInt16(data[index]) | UInt16(data[index + 1]) << 8
    }

    private func u32(_ data: Data, _ index: Int) -> UInt32 {
        UInt32(u16(data, index)) | UInt32(u16(data, index + 2)) << 16
    }
}
