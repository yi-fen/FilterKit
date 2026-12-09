import Foundation

/// The single installation entry point for every acquisition surface. Callers may
/// identify provenance, but only inspected input type selects Native or DPKG.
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

    public func install(_ url: URL, targetBundleIdentifier: String? = nil,
                        source: PluginInstallationSource = .applicationsManual) throws -> PluginInstallResult {
        let results = install([url], targetBundleIdentifier: targetBundleIdentifier, source: source)
        guard let result = results.first else { throw PluginInstallError.unsupportedInput }
        if result.status == .failed { throw PluginInstallError.commandFailed(result.message) }
        return result
    }

    public func install(_ urls: [URL], targetBundleIdentifier: String? = nil,
                        source: PluginInstallationSource = .applicationsManual) -> [PluginInstallResult] {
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
                    results.append(try install(inspection, source: source))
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

    /// Downloaded DEBs use exactly the same inspection, routing, execution and
    /// receipt path as manually selected DEBs; only provenance differs.
    public func installDownloaded(_ debURL: URL) throws -> PluginInstallResult {
        try install(debURL, targetBundleIdentifier: nil, source: .pluginSources)
    }

    private func install(_ inspection: PluginInspection, source: PluginInstallationSource) throws -> PluginInstallResult {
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
                && previous?.recordState == .complete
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

            let informationStatus: PluginInformationStatus = inspection.plistURL == nil ? .autoCompletable : .complete
            let record = PluginInstallationRecord(identifier: inspection.pluginIdentifier, source: source,
                inputKind: inspection.kind, informationStatus: informationStatus, backend: .native,
                ownership: .filterKit, installedPaths: installed)
            let recordState: PluginInstallationRecordState
            let message: String
            do {
                // The durable installation receipt is authoritative. The legacy pair
                // registry is maintained as a compatibility mirror, never written first.
                try registry.registerInstallation(record)
                do {
                    try registry.register(identifier: inspection.pluginIdentifier, dylibPath: installed[0], plistPath: installed[1])
                    recordState = .complete
                    message = canReplace
                        ? "FilterKit Native 插件已升级；新旧文件替换和部署后验证完成。重新启动目标应用后由 ElleKit 尝试加载。"
                        : "插件文件已由 FilterKit Native 首次部署并完成验证；重新启动目标应用后由 ElleKit 尝试加载。"
                } catch {
                    recordState = .complete
                    message = "插件已部署，主要安装记录已保存；兼容登记同步失败：\(error.localizedDescription)"
                }
            } catch {
                recordState = .partial
                message = "插件文件已部署，但主要安装记录写入失败：\(error.localizedDescription)。现有文件不会被自动删除，以免破坏原有安装。"
            }
            return PluginInstallResult(status: .deployed, pluginIdentifier: inspection.pluginIdentifier,
                installedPaths: installed, message: message, ownership: .filterKit,
                installationRecordState: recordState)

        case .dpkg:
            let receipt = try dpkg.install(inspection.sourceURL)
            let dylibPaths = receipt.installedPaths.filter { URL(fileURLWithPath: $0).pathExtension == "dylib" }
            let componentNames = Array(Set(dylibPaths.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })).sorted()
            let componentRecords: [PluginInstallationRecord] = componentNames.isEmpty
                ? [PluginInstallationRecord(identifier: "dpkg:" + receipt.package.identifier, source: source,
                    inputKind: .deb, informationStatus: .unknown, backend: .dpkg, ownership: .dpkg,
                    packageIdentifier: receipt.package.identifier, packageVersion: receipt.package.version,
                    installedPaths: receipt.installedPaths)]
                : componentNames.map { component in
                    let componentPaths = receipt.installedPaths.filter {
                        URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent == component
                            && ["dylib", "plist"].contains(URL(fileURLWithPath: $0).pathExtension)
                    }
                    return PluginInstallationRecord(identifier: component, source: source,
                        inputKind: .deb, informationStatus: .unknown, backend: .dpkg, ownership: .dpkg,
                        packageIdentifier: receipt.package.identifier, packageVersion: receipt.package.version,
                        installedPaths: componentPaths)
                }
            let recordState: PluginInstallationRecordState
            let message: String
            do {
                try registry.registerInstallations(componentRecords, packageIdentifier: receipt.package.identifier)
                recordState = .complete
                message = receipt.message + "；已登记 \(componentNames.count) 个插件组件及其 DPKG 包归属"
            } catch {
                recordState = .partial
                message = receipt.message + "；安装成功但 FilterKit 安装记录写入失败：\(error.localizedDescription)"
            }
            return PluginInstallResult(status: .installedByDPKG, pluginIdentifier: receipt.package.identifier,
                message: message, ownership: .dpkg, installationRecordState: recordState,
                dpkgPackage: receipt.package)

        case nil:
            throw PluginInstallError.unsupportedInput
        }
    }
}
