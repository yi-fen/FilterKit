import Foundation

/// The single installation entry point. File format selects the executor only:
/// DEB always goes through DPKG; dylib/plist/ZIP goes through Native deployment.
/// Acquisition entry point is not persisted and never decides ownership.
public struct PluginInstallationService {
    private let inspector: PluginInspector
    private let paths: InjectionPathProvider
    private let deployer: FileDeployer
    private let dpkg: DPKGInstaller
    private let registry: ManagedPluginRegistry

    public init(inspector: PluginInspector = .init(), paths: InjectionPathProvider = .init(),
                deployer: FileDeployer = .init(), dpkg: DPKGInstaller = .init(),
                registry: ManagedPluginRegistry = .init()) {
        self.inspector = inspector; self.paths = paths; self.deployer = deployer
        self.dpkg = dpkg; self.registry = registry
    }

    public func install(_ url: URL, targetBundleIdentifier: String? = nil) throws -> PluginInstallResult {
        let results = install([url], targetBundleIdentifier: targetBundleIdentifier)
        guard let result = results.first else { throw PluginInstallError.unsupportedInput }
        if result.status == .failed { throw PluginInstallError.commandFailed(result.message) }
        return result
    }

    public func install(_ urls: [URL], targetBundleIdentifier: String? = nil) -> [PluginInstallResult] {
        let selectedPaths = Set(urls.map { $0.standardizedFileURL.path })
        var seenIdentities = Set<String>()
        var results: [PluginInstallResult] = []

        for url in urls {
            if url.pathExtension.lowercased() == "plist" {
                let pairedDylib = url.deletingPathExtension().appendingPathExtension("dylib").standardizedFileURL.path
                if selectedPaths.contains(pairedDylib) { continue }
            }
            do {
                let inspection = try inspector.inspect(url, targetBundleIdentifier: targetBundleIdentifier)
                let identity = (inspection.dylibURL ?? inspection.sourceURL).standardizedFileURL.path
                guard seenIdentities.insert(identity).inserted else {
                    if let workspace = inspection.workspaceURL { try? FileManager.default.removeItem(at: workspace) }
                    continue
                }
                do {
                    results.append(try install(inspection))
                } catch {
                    results.append(PluginInstallResult(status: .failed,
                        pluginIdentifier: inspection.pluginIdentifier, message: error.localizedDescription))
                }
                if let workspace = inspection.workspaceURL { try? FileManager.default.removeItem(at: workspace) }
            } catch {
                results.append(PluginInstallResult(status: .failed,
                    pluginIdentifier: url.deletingPathExtension().lastPathComponent,
                    message: error.localizedDescription))
            }
        }
        return results
    }

    private func install(_ inspection: PluginInspection) throws -> PluginInstallResult {
        switch inspection.route {
        case .nativeFiles:
            guard let dylib = inspection.dylibURL, let plist = inspection.generatedPlist else {
                throw PluginInstallError.unsupportedInput
            }
            let directory = try paths.resolve()
            let dylibPath = URL(fileURLWithPath: directory.path).appendingPathComponent(dylib.lastPathComponent).standardizedFileURL.path
            let plistName = URL(fileURLWithPath: dylib.lastPathComponent).deletingPathExtension().lastPathComponent + ".plist"
            let plistPath = URL(fileURLWithPath: directory.path).appendingPathComponent(plistName).standardizedFileURL.path
            let previous = registry.installationRecord(identifier: inspection.pluginIdentifier)
            let expectedPaths = Set([dylibPath, plistPath])
            let previousPaths = Set(previous?.installedPaths ?? [])
            let hasTrustedNativeReceipt = previous?.ownership == .filterKit
                && previous?.backend == .native
                && previousPaths == expectedPaths
            let dpkgResolver = DPKGPackageOwnershipResolver()
            let dylibOwner = dpkgResolver.ownership(of: dylibPath)
            let plistOwner = dpkgResolver.ownership(of: plistPath)
            if case .owned(let package) = dylibOwner {
                throw PluginInstallError.destinationAlreadyExists("\(dylibPath)（由 DPKG 包 \(package.identifier) 管理）")
            }
            if case .owned(let package) = plistOwner {
                throw PluginInstallError.destinationAlreadyExists("\(plistPath)（由 DPKG 包 \(package.identifier) 管理）")
            }
            let canReplace = hasTrustedNativeReceipt
                && dylibOwner == .notOwned
                && plistOwner == .notOwned
            let installed = try deployer.deploy(dylib: dylib, plistData: plist, into: directory,
                                                 allowReplacingExisting: canReplace)
            guard installed.count >= 2 else { throw PluginInstallError.fileVerificationFailed(directory.path) }

            let record = PluginInstallationRecord(identifier: inspection.pluginIdentifier,
                backend: .native, ownership: .filterKit, installedPaths: installed)
            let message: String
            do {
                try registry.registerInstallation(record)
                guard registry.containsNativeInstallation(identifier: inspection.pluginIdentifier,
                    dylibPath: installed[0], plistPath: installed[1]) else {
                    throw PluginInstallError.installationRecordMissing
                }
                message = canReplace
                    ? "FilterKit Native 插件已升级；文件替换、部署验证及管理记录复核完成。重新启动目标应用后由 ElleKit 尝试加载。"
                    : "插件文件已由 FilterKit Native 首次部署并完成验证，管理记录已复核；重新启动目标应用后由 ElleKit 尝试加载。"
            } catch {
                throw PluginInstallError.commandFailed("文件已部署，但 FilterKit Native 管理记录未能写入并复核：\(error.localizedDescription)")
            }
            return PluginInstallResult(status: .deployed, pluginIdentifier: inspection.pluginIdentifier,
                installedPaths: installed, message: message, ownership: .filterKit)

        case .dpkg:
            // A DEB's validity and payload are validated by dpkg-deb, then the whole
            // package is installed by DPKG. No FilterKit receipt is used to claim DPKG
            // ownership; inventory resolves that from status + info/*.list.
            let receipt = try dpkg.install(inspection.sourceURL)
            return PluginInstallResult(status: .installedByDPKG,
                pluginIdentifier: receipt.package.identifier,
                message: receipt.message + "；插件归属将以 DPKG status 与 info/*.list 数据库为准。",
                ownership: .dpkg, dpkgPackage: receipt.package)

        case nil:
            throw PluginInstallError.unsupportedInput
        }
    }
}
