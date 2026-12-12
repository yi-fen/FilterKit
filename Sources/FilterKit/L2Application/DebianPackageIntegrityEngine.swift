import Foundation

public enum DebianPackageIntegrityClassification: String, Sendable, Equatable {
    case completeDeb
    case incompletePluginDeb
    case invalidDeb
    case unknownDeb
}

public struct DebianArchiveMember: Sendable, Equatable {
    public let name: String
    public let size: UInt64
    public let dataOffset: UInt64
}

public struct DebianPackageIntegrityReport: Sendable, Equatable {
    public let classification: DebianPackageIntegrityClassification
    public let members: [DebianArchiveMember]
    public let diagnostics: [String]
    public let formatVersion: String?

    public var isStructurallyComplete: Bool { classification == .completeDeb }
}

/// Read-only, bounded parser for the outer Debian ar container.
/// It never extracts or executes package content. `dpkg-deb` remains authoritative
/// for control metadata, compressed tar decoding and installability.
public struct DebianPackageIntegrityEngine: Sendable {
    public let maximumArchiveSize: UInt64

    public init(maximumArchiveSize: UInt64 = 2 * 1024 * 1024 * 1024) {
        self.maximumArchiveSize = maximumArchiveSize
    }

    public func inspect(_ url: URL) throws -> DebianPackageIntegrityReport {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let fileSize = values.fileSize, fileSize >= 8,
              UInt64(fileSize) <= maximumArchiveSize else {
            return report(.invalidDeb, [], "输入不是受支持的普通文件，或 DEB 超出大小限制")
        }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return inspectArchive(data)
    }

    public func inspectArchive(_ data: Data) -> DebianPackageIntegrityReport {
        guard data.count >= 8, data.prefix(8) == Data("!<arch>\n".utf8) else {
            return report(.invalidDeb, [], "缺少 ar Archive Magic")
        }

        var cursor = 8
        var members: [DebianArchiveMember] = []
        var memberNames = Set<String>()
        var longNameTable = Data()

        while cursor < data.count {
            guard data.count - cursor >= 60 else {
                return report(.invalidDeb, members, "ar 成员头部被截断")
            }
            let header = Data(data[cursor..<(cursor + 60)])
            guard header[58] == 0x60, header[59] == 0x0A else {
                return report(.invalidDeb, members, "ar 成员头部结束标记无效")
            }

            let rawName = asciiTrim(header[0..<16])
            let sizeText = asciiTrim(header[48..<58])
            guard !sizeText.isEmpty, sizeText.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let declaredSize = UInt64(sizeText), declaredSize <= UInt64(Int.max) else {
                return report(.invalidDeb, members, "ar 成员长度字段无效")
            }
            let bodyStart = cursor + 60
            guard declaredSize <= UInt64(data.count - bodyStart) else {
                return report(.invalidDeb, members, "ar 成员数据越界或文件被截断")
            }
            let bodyEnd = bodyStart + Int(declaredSize)
            var name = rawName
            var payloadOffset = bodyStart
            var payloadSize = declaredSize

            if rawName == "//" {
                longNameTable = Data(data[bodyStart..<bodyEnd])
            } else if rawName == "/" || rawName == "/SYM64/" {
                // Symbol tables are legal ar members and are not Debian payload members.
            } else if rawName.hasPrefix("#1/") {
                guard let nameLength = UInt64(rawName.dropFirst(3)), nameLength > 0,
                      nameLength <= declaredSize, nameLength <= UInt64(Int.max) else {
                    return report(.invalidDeb, members, "BSD 扩展成员名称长度无效")
                }
                let nameEnd = bodyStart + Int(nameLength)
                name = String(decoding: data[bodyStart..<nameEnd], as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                payloadOffset = nameEnd
                payloadSize -= nameLength
            } else if rawName.hasPrefix("/"), rawName.count > 1 {
                let offsetText = String(rawName.dropFirst())
                guard let nameOffset = Int(offsetText), nameOffset >= 0, nameOffset < longNameTable.count else {
                    return report(.invalidDeb, members, "GNU 长文件名引用无效")
                }
                let tail = longNameTable[nameOffset...]
                let end = tail.firstRange(of: Data([0x0A]))?.lowerBound ?? tail.endIndex
                name = String(decoding: tail[..<end], as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/\0"))
            } else {
                if name.hasSuffix("/") { name.removeLast() }
            }

            if rawName != "//" && rawName != "/" && rawName != "/SYM64/" {
                guard !name.isEmpty, !name.contains("\0"), memberNames.insert(name).inserted else {
                    return report(.invalidDeb, members, "ar 成员名称为空或重复：\(name)")
                }
                members.append(DebianArchiveMember(name: name, size: payloadSize, dataOffset: UInt64(payloadOffset)))
            }

            let paddedSize = declaredSize + (declaredSize % 2)
            guard paddedSize <= UInt64(Int.max), UInt64(bodyStart) + paddedSize <= UInt64(data.count) else {
                return report(.invalidDeb, members, "ar 成员 Padding 越界")
            }
            if declaredSize % 2 == 1 {
                let paddingIndex = bodyEnd
                guard data[paddingIndex] == 0x0A else {
                    return report(.invalidDeb, members, "ar 奇数字节成员缺少换行 Padding")
                }
            }
            cursor = bodyStart + Int(paddedSize)
        }

        guard cursor == data.count else { return report(.invalidDeb, members, "ar 尾部无法解析") }

        let hasBinary = memberNames.contains("debian-binary")
        let controlMembers = members.filter { Self.isTarMember($0.name, base: "control.tar") }
        let dataMembers = members.filter { Self.isTarMember($0.name, base: "data.tar") }
        let pluginMembers = members.filter {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".dylib") || lower.hasSuffix(".plist")
        }

        guard hasBinary, let binary = members.first(where: { $0.name == "debian-binary" }) else {
            if !pluginMembers.isEmpty {
                return report(.incompletePluginDeb, members, "识别到插件组件，但缺少标准 Debian 核心成员；不能交给 DPKG")
            }
            return report(.unknownDeb, members, "ar 容器有效，但不是可确认的标准 Debian 包")
        }
        guard binary.size == 4, Self.memberData(binary, in: data) == Data("2.0\n".utf8) else {
            return report(.invalidDeb, members, "debian-binary 长度或版本无效")
        }
        guard controlMembers.count <= 1, dataMembers.count <= 1 else {
            return report(.invalidDeb, members, "control.tar 或 data.tar 出现重复成员")
        }
        guard controlMembers.count == 1, dataMembers.count == 1 else {
            if !pluginMembers.isEmpty {
                return report(.incompletePluginDeb, members, "识别到插件组件，但 DEB 缺少 control.tar 或 data.tar")
            }
            return report(.unknownDeb, members, "Debian 核心成员不完整，无法确认是可安装 DEB")
        }

        guard let control = controlMembers.first, let payload = dataMembers.first,
              let binaryIndex = members.firstIndex(where: { $0.name == binary.name }),
              let controlIndex = members.firstIndex(where: { $0.name == control.name }),
              let payloadIndex = members.firstIndex(where: { $0.name == payload.name }),
              binaryIndex < controlIndex, controlIndex < payloadIndex else {
            return report(.invalidDeb, members, "核心成员顺序必须为 debian-binary、control.tar、data.tar")
        }

        guard Self.hasRecognizedArchivePayload(control, in: data),
              Self.hasRecognizedArchivePayload(payload, in: data) else {
            return report(.invalidDeb, members, "control.tar 或 data.tar 内容与其声明的压缩格式不匹配")
        }

        return DebianPackageIntegrityReport(classification: .completeDeb, members: members,
            diagnostics: ["外层 ar 与 Debian 核心成员结构通过；仍须由 dpkg-deb 验证 control、payload 和可安装性"],
            formatVersion: "2.0")
    }

    private static func isTarMember(_ name: String, base: String) -> Bool {
        guard name == base || name.hasPrefix(base + ".") else { return false }
        let suffix = String(name.dropFirst(base.count))
        return ["", ".gz", ".xz", ".bz2", ".zst", ".lzma", ".lz4"].contains(suffix)
    }

    private static func hasRecognizedArchivePayload(_ member: DebianArchiveMember, in data: Data) -> Bool {
        guard member.dataOffset <= UInt64(data.count), member.size <= UInt64(data.count),
              member.dataOffset + member.size <= UInt64(data.count), member.size > 0 else { return false }
        let start = Int(member.dataOffset)
        let end = start + Int(member.size)
        let bytes = data[start..<end]
        let name = member.name
        if name.hasSuffix(".gz") { return bytes.count >= 10 && bytes.starts(with: [0x1F, 0x8B, 0x08]) }
        if name.hasSuffix(".xz") { return bytes.count >= 8 && bytes.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) }
        if name.hasSuffix(".bz2") { return bytes.count >= 4 && bytes.starts(with: [0x42, 0x5A, 0x68]) }
        if name.hasSuffix(".zst") { return bytes.count >= 4 && bytes.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) }
        if name.hasSuffix(".lz4") { return bytes.count >= 4 && bytes.starts(with: [0x04, 0x22, 0x4D, 0x18]) }
        if name.hasSuffix(".lzma") { return bytes.count >= 13 }
        // An uncompressed tar must contain at least one complete 512-byte header/block.
        return bytes.count >= 512
    }

    private static func memberData(_ member: DebianArchiveMember, in data: Data) -> Data? {
        guard member.dataOffset <= UInt64(data.count), member.size <= UInt64(data.count),
              member.dataOffset + member.size <= UInt64(data.count) else { return nil }
        let start = Int(member.dataOffset)
        return Data(data[start..<(start + Int(member.size))])
    }

    private func asciiTrim(_ bytes: Data.SubSequence) -> String {
        String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    private func report(_ classification: DebianPackageIntegrityClassification,
                        _ members: [DebianArchiveMember], _ diagnostic: String) -> DebianPackageIntegrityReport {
        DebianPackageIntegrityReport(classification: classification, members: members,
                                     diagnostics: [diagnostic], formatVersion: nil)
    }
}
