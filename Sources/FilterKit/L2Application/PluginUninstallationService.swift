import Foundation

/// Single ownership-aware uninstall decision point. Native files are removed only
/// from a matching FilterKit receipt; DPKG is always removed at package granularity.
public struct PluginUninstallationService {
    private let paths: InjectionPathProvider
    private let deployer: FileDeployer
    private let dpkg: DPKGInstaller
    private let registry: ManagedPluginRegistry

    public init(paths: InjectionPathProvider = .init(), deployer: FileDeployer = .init(),
                dpkg: DPKGInstaller = .init(), registry: ManagedPluginRegistry = .init()) {
        self.paths = paths; self.deployer = deployer; self.dpkg = dpkg; self.registry = registry
    }

    public enum Decision: Equatable {
        case native(identifier: String)
        case dpkgPackage(identifier: String)
        case blocked(PluginInstallError)
    }

    public static func decision(for plugin: PluginInventoryItem, inventory: [PluginInventoryItem]) -> Decision {
        switch plugin.ownership {
        case .filterKit:
            return .native(identifier: plugin.identifier)
        case .dpkg:
            guard let package = plugin.dpkgPackage else { return .blocked(.ownershipUnknown) }
            let siblings = inventory.filter { $0.dpkgPackage?.identifier == package.identifier }
            if siblings.count > 1 {
                return .blocked(.sharedDPKGPackage(package.identifier, siblings.map(\.identifier).sorted()))
            }
            return .dpkgPackage(identifier: package.identifier)
        case .externalOrUnknown:
            return .blocked(.ownershipUnknown)
        }
    }

    /// Removes a Native plugin. The caller must supply the currently scanned item;
    /// the stored receipt, ownership and active directory are rechecked before deletion.
    public func uninstallNative(identifier: String) throws {
        guard let record = registry.installationRecord(identifier: identifier),
              record.ownership == .filterKit, record.backend == .native,
              record.recordState == .complete else { throw PluginInstallError.installationRecordMissing }
        let directory = try paths.resolve()
        try deployer.remove(installedPaths: record.installedPaths, from: directory)
        try registry.removeNativeEntry(identifier: identifier)
        try registry.removeInstallationRecord(identifier: identifier)
        NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
    }

    /// DPKG uninstall is explicitly package-scoped. This method intentionally does
    /// not offer per-dylib deletion for a DPKG-owned component.
    public func uninstallDPKGPackage(_ packageIdentifier: String) throws {
        let records = registry.installationRecords(packageIdentifier: packageIdentifier)
        // Sileo and other DPKG frontends do not create FilterKit receipts. A caller
        // reaches this method only after inventory has established DPKG ownership
        // from dpkg-query -S; therefore absence of our own receipt is not a blocker.
        guard records.allSatisfy({ $0.ownership == .dpkg && $0.backend == .dpkg }) else {
            throw PluginInstallError.ownershipUnknown
        }
        try dpkg.remove(packageIdentifier: packageIdentifier)
        try registry.removeInstallationRecords(packageIdentifier: packageIdentifier)
        NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
    }

    /// A selected component cannot silently remove sibling plugins from the same
    /// Debian package. The UI can then ask for an explicit package-level action.
    public func uninstall(_ plugin: PluginInventoryItem, inventory: [PluginInventoryItem]) throws {
        switch Self.decision(for: plugin, inventory: inventory) {
        case .native(let identifier): try uninstallNative(identifier: identifier)
        case .dpkgPackage(let identifier): try uninstallDPKGPackage(identifier)
        case .blocked(let error): throw error
        }
    }
}
