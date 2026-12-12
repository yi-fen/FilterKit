import Foundation

/// Coordinates RootHide conversion as a bounded transaction. The source DEB is
/// never modified; a converted artifact is returned only after its outer Debian
/// archive has passed the same structural validator used for incoming packages.
/// DPKG remains responsible for authoritative control/payload/installability checks.
public struct RootHideConversionEngine {
    private let integrity: DebianPackageIntegrityEngine
    private let converter: RootHideDebConverter
    private let fileManager: FileManager

    public init(integrity: DebianPackageIntegrityEngine = .init(),
                converter: RootHideDebConverter = .init(),
                fileManager: FileManager = .default) {
        self.integrity = integrity
        self.converter = converter
        self.fileManager = fileManager
    }

    public func convertIfNeeded(_ source: URL, environment: JailbreakEnvironment,
                                architecture: String, payloadListing: String) throws -> URL? {
        let sourceReport = try integrity.inspect(source)
        guard sourceReport.classification == .completeDeb else {
            throw PluginInstallError.commandFailed(
                "RootHide 转换拒绝非完整 DEB：\(sourceReport.classification.rawValue)")
        }

        let converted: URL?
        do {
            converted = try converter.convertIfNeeded(source, environment: environment,
                architecture: architecture, payloadListing: payloadListing)
        } catch {
            throw RootHideConversionFallbackError(sourceDebURL: source,
                reason: error.localizedDescription)
        }
        guard let converted else { return nil }

        let outputReport: DebianPackageIntegrityReport
        do {
            outputReport = try integrity.inspect(converted)
        } catch {
            try? fileManager.removeItem(at: converted)
            throw RootHideConversionFallbackError(sourceDebURL: source,
                reason: "转换产物结构验证失败：\(error.localizedDescription)",
                stage: .convertedArtifactValidation)
        }
        guard outputReport.classification == .completeDeb else {
            try? fileManager.removeItem(at: converted)
            throw RootHideConversionFallbackError(sourceDebURL: source,
                reason: "转换产物未通过 DEB 结构验证：\(outputReport.diagnostics.joined(separator: "；"))",
                stage: .convertedArtifactValidation)
        }
        return converted
    }

    /// Removes only a temporary converted artifact. Never pass the original input here.
    public func discardConvertedArtifact(_ url: URL, original: URL) {
        guard url.standardizedFileURL != original.standardizedFileURL,
              url.lastPathComponent.hasPrefix("FilterKit-RootHide-") else { return }
        try? fileManager.removeItem(at: url)
    }
}
