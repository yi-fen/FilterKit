import Foundation

/// One uninstall decision point. A DPKG-owned dylib is removed by Package Identifier;
/// a non-DPKG plugin is removed as its discovered dylib/plist pair after UI confirmation.
public struct PluginUninstallationService {
    private let paths: InjectionPathProvider
    private let nativeExecutor: NativeDeploymentExecutor
    private let dpkg: DPKGInstaller
    private let dpkgIndex: DPKGPackageDatabaseIndex

    public init(paths: InjectionPathProvider = .init(), deployer: FileDeployer = .init(),
                dpkg: DPKGInstaller = .init(), dpkgIndex: DPKGPackageDatabaseIndex = .init()) {
        self.paths = paths
        self.nativeExecutor = NativeDeploymentExecutor(deployer: deployer)
        self.dpkg = dpkg
        self.dpkgIndex = dpkgIndex
    }

    public enum Decision: Equatable {
        case directFiles(identifier: String)
        case dpkgPackage(identifier: String)
    }

    /// DPKG package ownership grants package-scoped uninstall independently of app associations.
    /// Non-DPKG direct-file removal remains gated by an installed ordinary-app association.
    public static func canUninstall(_ plugin: PluginInventoryItem,
                                    hasOrdinaryUserApplicationAssociation: Bool) -> Bool {
        if plugin.ownership == .dpkg, plugin.dpkgPackage != nil { return true }
        return hasOrdinaryUserApplicationAssociation
    }

    public static func decision(for plugin: PluginInventoryItem) -> Decision {
        if let package = plugin.dpkgPackage, plugin.ownership == .dpkg {
            return .dpkgPackage(identifier: package.identifier)
        }
        return .directFiles(identifier: plugin.identifier)
    }

    public func uninstallDPKGPackage(_ packageIdentifier: String) throws {
        // DPKG's own database is authoritative. No FilterKit receipt is required.
        try dpkg.remove(packageIdentifier: packageIdentifier)
        NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
    }

    /// Force-removes only the exact pair currently discovered in the active ElleKit
    /// directory. FileDeployer validates both paths against that directory before rm.
    public func forceUninstallFiles(_ plugin: PluginInventoryItem) throws {
        let directory = try paths.resolve()
        switch dpkgIndex.ownership(of: plugin.dylibURL, directory: directory) {
        case .owned(let package):
            throw PluginInstallError.commandFailed("该插件当前属于 DPKG 软件包 \(package.identifier)，必须通过 DPKG 卸载，不能直接删除文件。")
        case .unknown, .notOwned:
            // The caller has already shown an explicit force-delete confirmation.
            // Unknown/ambiguous ownership intentionally follows this path; a known
            // DPKG owner is the only state that redirects to package removal.
            break
        }
        let pathsToRemove = [plugin.dylibURL.standardizedFileURL.path,
                             plugin.plistURL.standardizedFileURL.path]
        try nativeExecutor.remove(installedPaths: pathsToRemove, from: directory)
        NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
    }

    /// Uninstalls one Plugins-list entry as a unit: a DPKG package or all Native components.
    public func uninstall(_ entry: PluginInventoryListEntry) throws {
        if let package = entry.dpkgPackage {
            try uninstallDPKGPackage(package.identifier)
            return
        }
        let directory = try paths.resolve()
        var pathsToRemove: [String] = []
        for component in entry.components {
            switch dpkgIndex.ownership(of: component.dylibURL, directory: directory) {
            case .owned(let package):
                throw PluginInstallError.commandFailed("组件 \(component.displayName) 属于 DPKG 软件包 \(package.identifier)，不能按 Native 文件组直接删除。")
            case .unknown, .notOwned:
                break
            }
            pathsToRemove.append(component.dylibURL.standardizedFileURL.path)
            pathsToRemove.append(component.plistURL.standardizedFileURL.path)
        }
        guard !pathsToRemove.isEmpty else { throw PluginInstallError.unsupportedInput }
        try nativeExecutor.remove(installedPaths: pathsToRemove, from: directory)
        NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
    }

    public func uninstall(_ plugin: PluginInventoryItem) throws {
        switch Self.decision(for: plugin) {
        case .dpkgPackage(let identifier): try uninstallDPKGPackage(identifier)
        case .directFiles: try forceUninstallFiles(plugin)
        }
    }
}
