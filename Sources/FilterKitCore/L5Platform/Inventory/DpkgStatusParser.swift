import Foundation

public struct DpkgPackageRecord: Equatable, Sendable {
    public let fields: [String: String]
    public var package: String { fields["Package"] ?? "" }
    public var version: String { fields["Version"] ?? "" }
    public var status: String { fields["Status"] ?? "" }
    public var statusIsValid: Bool {
        let tokens = status.split(whereSeparator: \.isWhitespace).map(String.init)
        return tokens.count == 3
            && ["install", "hold", "deinstall", "purge", "unknown"].contains(tokens[0])
            && ["ok", "reinstreq"].contains(tokens[1])
            && ["not-installed", "config-files", "installed", "unpacked", "half-installed", "half-configured", "triggers-awaited", "triggers-pending"].contains(tokens[2])
    }
    public var isInstalled: Bool {
        guard statusIsValid else { return false }
        let state = status.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        return ["installed", "unpacked", "half-installed", "half-configured", "triggers-awaited", "triggers-pending"].contains(state)
    }
    public var isConfigured: Bool {
        let tokens = status.split(whereSeparator: \.isWhitespace)
        return tokens.count == 3 && ["install", "hold"].contains(String(tokens[0]))
            && tokens[1] == "ok" && tokens[2] == "installed"
    }
}

/// Parses Debian control paragraphs, including continuation lines and CRLF files.
public enum DpkgStatusParser {
    public static func parse(_ text: String) -> [DpkgPackageRecord] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n\n")
        return paragraphs.compactMap { paragraph in
            var fields: [String: String] = [:]
            var currentKey: String?
            for line in paragraph.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    if let key = currentKey { fields[key, default: ""] += "\n" + line.trimmingCharacters(in: .whitespaces) }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { currentKey = nil; continue }
                let key = String(line[..<colon])
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                fields[key] = value
                currentKey = key
            }
            guard let package = fields["Package"], !package.isEmpty else { return nil }
            return DpkgPackageRecord(fields: fields)
        }
    }
}
