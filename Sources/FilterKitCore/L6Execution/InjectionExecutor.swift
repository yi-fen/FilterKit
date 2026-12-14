import Foundation

public enum InjectionExecutionError: Error, Equatable {
    case notImplemented
    case unsupportedEnvironment
    case blockedByPolicy
}

/// Platform-specific execution boundary. Concrete filesystem/launchd/injection mutations
/// remain separate from authorization so policy can be tested without touching device state.
public protocol InjectionExecuting: Sendable {
    func validate(plugin: Plugin, application: InstalledApplication) async throws
}

/// Mandatory policy gate for any platform executor. It consumes the same two persisted
/// switches used by the UI and refuses to pass control to the platform adapter when either
/// switch is OFF or the APP↔plugin relation is no longer valid.
public struct PolicyGatedInjectionExecutor: InjectionExecuting {
    private let decisions: PluginInjectionDecisionService
    private let downstream: any InjectionExecuting

    public init(decisions: PluginInjectionDecisionService, downstream: any InjectionExecuting) {
        self.decisions = decisions
        self.downstream = downstream
    }

    public func validate(plugin: Plugin, application: InstalledApplication) async throws {
        let allowed = try await decisions.shouldInject(
            pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier
        )
        guard allowed else { throw InjectionExecutionError.blockedByPolicy }
        try await downstream.validate(plugin: plugin, application: application)
    }
}
