import Foundation

/// The single policy point for choosing the installation owner.
/// This router never performs conversion, extraction, or installation itself.
public struct UnifiedInstallRouter: Sendable {
    public enum Route: Sendable, Equatable {
        case native
        case dpkg
    }

    public enum FailureStage: Sendable, Equatable {
        case inputInspection
        case rootHideConversion
        case convertedArtifactValidation
        case dpkgExecution
        case nativeDeployment
    }

    public enum Recovery: Sendable, Equatable {
        case none
        case nativeFallback
    }

    public init() {}

    /// The inspection result is authoritative. A DEB must never be routed to
    /// Native merely because its filename or payload resembles a plugin.
    public func route(for inspection: PluginInspection) throws -> Route {
        guard let inspectedRoute = inspection.route else {
            throw PluginInstallError.unsupportedInput
        }
        switch (inspection.kind, inspectedRoute) {
        case (.deb, .dpkg):
            return .dpkg
        case (.deb, .nativeFiles) where inspection.confirmedIncompletePluginDeb:
            return .native
        case (.dylib, .nativeFiles), (.plist, .nativeFiles), (.zip, .nativeFiles):
            return .native
        default:
            throw PluginInstallError.commandFailed("输入类型与检查结果的安装路由不一致")
        }
    }

    /// Native fallback is deliberately restricted to a RootHide conversion
    /// failure or a failed validation of the converted artifact. A DPKG
    /// installation failure must never trigger Native installation.
    public func recovery(for failure: FailureStage) -> Recovery {
        switch failure {
        case .rootHideConversion, .convertedArtifactValidation:
            return .nativeFallback
        case .inputInspection, .dpkgExecution, .nativeDeployment:
            return .none
        }
    }
}
