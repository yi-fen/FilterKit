public enum JailbreakEnvironment: String, Sendable {
    case rootless
    case rootHide
    case unknown
}

public struct EnvironmentDetectionResult: Equatable, Sendable {
    public let environment: JailbreakEnvironment
    public let evidence: [String]
    public init(environment: JailbreakEnvironment, evidence: [String]) {
        self.environment = environment
        self.evidence = evidence
    }
}

public protocol JailbreakEnvironmentDetecting: Sendable {
    func detect() -> EnvironmentDetectionResult
}
