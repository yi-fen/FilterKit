import Foundation

public enum AnalysisConfidence: String, Sendable { case confirmed, probable, insufficient }

public struct PluginTargetCandidate: Equatable, Sendable {
    public let bundleIdentifier: String
    public let confidence: AnalysisConfidence
    public let evidence: [String]
    public init(bundleIdentifier: String, confidence: AnalysisConfidence, evidence: [String]) {
        self.bundleIdentifier = bundleIdentifier
        self.confidence = confidence
        self.evidence = evidence
    }
}

/// Analysis is advisory in 0.0.1. No candidate is written into a live injection filter.
public protocol PluginTargetAnalyzing: Sendable {
    func candidates(for pluginURL: URL) async throws -> [PluginTargetCandidate]
}
