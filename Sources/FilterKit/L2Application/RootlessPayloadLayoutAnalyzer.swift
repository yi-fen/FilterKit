import Foundation

public enum RootlessPayloadLayout: String, Sendable, Equatable {
    case standardVarJB
    case rootFilesystemOnly
    case mixedVarJBAndRootFilesystem
    case metadataOnly
    case emptyOrUnrecognized
}

public struct RootlessPayloadLayoutReport: Sendable, Equatable {
    public let layout: RootlessPayloadLayout
    public let payloadPaths: [String]
    public let rootlessPaths: [String]
    public let rootFilesystemPaths: [String]
    public let diagnostics: [String]

    public var containsRootlessPayload: Bool { !rootlessPaths.isEmpty }
}

/// Classifies the payload paths reported by `dpkg-deb --contents`.
/// This is deliberately read-only: it does not extract files or make install
/// decisions on its own. A complete DEB remains owned by DPKG.
public struct RootlessPayloadLayoutAnalyzer: Sendable {
    public init() {}

    public func analyze(payloadListing: String) -> RootlessPayloadLayoutReport {
        let trimmed = payloadListing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return report(.metadataOnly, [], [], [], "Payload 列表为空；按 MetadataOnly 处理")
        }

        var paths = Set<String>()
        var unrecognizedLines = 0
        for line in payloadListing.split(whereSeparator: \.isNewline) {
            guard let path = Self.extractPath(from: String(line)),
                  let normalized = Self.normalize(path), normalized != "/" else {
                unrecognizedLines += 1
                continue
            }
            paths.insert(normalized)
        }

        let sorted = paths.sorted()
        guard !sorted.isEmpty else {
            return report(.emptyOrUnrecognized, [], [], [], "Payload 列表非空，但未能解析出安全的归档路径")
        }

        let rootless = sorted.filter { $0 == "/var/jb" || $0.hasPrefix("/var/jb/") }
        // Ignore structural parent directories (for example ./var/) that tar
        // may include solely to contain the /var/jb tree.
        let rootFilesystem = sorted.filter { path in
            let isRootless = path == "/var/jb" || path.hasPrefix("/var/jb/")
            let isParentOfRootless = rootless.contains { $0.hasPrefix(path.hasSuffix("/") ? path : path + "/") }
                && (path == "/var" || path == "/")
            return !isRootless && !isParentOfRootless
        }
        let layout: RootlessPayloadLayout
        if !rootless.isEmpty && !rootFilesystem.isEmpty {
            layout = .mixedVarJBAndRootFilesystem
        } else if !rootless.isEmpty {
            layout = .standardVarJB
        } else {
            layout = .rootFilesystemOnly
        }
        let note = unrecognizedLines == 0
            ? "成功解析 \(sorted.count) 个 Payload 路径"
            : "成功解析 \(sorted.count) 个 Payload 路径；另有 \(unrecognizedLines) 行无法识别并已忽略"
        return report(layout, sorted, rootless, rootFilesystem, note)
    }

    /// dpkg-deb --contents emits tar-style metadata followed by `./path`.
    /// Searching for the path marker rather than splitting on whitespace keeps
    /// filenames containing spaces intact.
    private static func extractPath(from line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if let range = line.range(of: "./") {
            return String(line[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Accept absolute paths from compatible dpkg implementations, but only
        // when they occur after the listing metadata rather than at column zero.
        if let slash = line.range(of: "/", range: line.index(line.startIndex, offsetBy: min(8, line.count))..<line.endIndex) {
            return String(line[slash.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func normalize(_ rawPath: String) -> String? {
        var value = rawPath
        if let arrow = value.range(of: " -> ") { value = String(value[..<arrow.lowerBound]) }
        if value.hasPrefix("./") { value.removeFirst(2) }
        while value.hasPrefix("/") { value.removeFirst() }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "/" }
        let components = value.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains("."), !components.contains(".."),
              !value.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        return "/" + components.joined(separator: "/")
    }

    private func report(_ layout: RootlessPayloadLayout, _ paths: [String], _ rootless: [String],
                        _ rootFilesystem: [String], _ diagnostic: String) -> RootlessPayloadLayoutReport {
        RootlessPayloadLayoutReport(layout: layout, payloadPaths: paths,
            rootlessPaths: rootless, rootFilesystemPaths: rootFilesystem,
            diagnostics: [diagnostic])
    }
}
