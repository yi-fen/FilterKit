import Foundation
import FilterKitCore

/// Shared progress/result for application-scoped operations; future Plugins pages observe the same state.
public struct OperationState: Sendable {
    public internal(set) var isRunning = false
    public internal(set) var currentOperation: String?
    public internal(set) var importInspection: PluginImportInspection?
    public internal(set) var lastResult: InjectionOperationResult?
    public internal(set) var lastError: String?
    public init() {}
}
