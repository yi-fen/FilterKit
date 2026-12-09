import Foundation

/// The single installation entry point. Inspected input type selects Native or DPKG;
/// installation provenance is not persisted or used as management evidence.
public struct PluginInstallationService {
    private let inspector: PluginInspector
    private let paths: InjectionPathProvider
    private let deployer: FileDeployer
    private let dpkg: DPKGInstaller

    public init(inspector: PluginInspector = .init(), paths: InjectionPathProvider = .init(),
                deployer: FileDeployer = .init(), dpkg: DPKGInstaller = .init()) {
        self.inspector = inspector; self.paths = paths; self.deployer = deployer
        self.dpkg = dpkg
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

    /// Plugin-source DEBs use the same DPKG execution path as manually selected DEBs.
    public func installDownloaded(_ debURL: URL) throws -> PluginInstallResult {
        try install(debURL, targetBundleIdentifier: nil)
    }

    private func install(_ inspection: PluginInspection) throws -> PluginInstallResult {
        switch inspection.route {
        case .nativeFiles:
            guard let dylib = inspection.dylibURL, let plist = inspection.generatedPlist else {
                throw PluginInstallError.unsupportedInput
            }
            let directory = try paths.resolve()
            let dylibPath = URL(fileURLWithPath: directory.path).appendingPathComponent(dylib.lastPathComponent).standardizedFileURL.path
            let dpkgIndex = DPKGPackageDatabaseIndex()
            if let package = dpkgIndex.packageOwning(
                dylibURL: URL(fileURLWithPath: dylibPath), directory: directory) {
                throw PluginInstallError.destinationAlreadyExists("\(dylibPath)（由 DPKG 包 \(package.identifier) 管理）")
            }
            // No installation receipt is written or consulted. Existing files are
            // never silently replaced; the live filesystem and DPKG .list are authoritative.
            let installed = try deployer.deploy(dylib: dylib, plistData: plist, into: directory)
            guard installed.count >= 2 else { throw PluginInstallError.fileVerificationFailed(directory.path) }
            let message = "FilterKit Native 文件部署完成并通过文件验证；重新启动目标应用后由 ElleKit 尝试加载。"
            return PluginInstallResult(status: .deployed, pluginIdentifier: inspection.pluginIdentifier,
                installedPaths: installed, message: message)

        case .dpkg:
            let receipt = try dpkg.install(inspection.sourceURL)
            return PluginInstallResult(status: .installedByDPKG,
                pluginIdentifier: receipt.package.identifier,
                installedPaths: receipt.installedPaths,
                message: receipt.message,
                dpkgPackage: receipt.package)

        case nil:
            throw PluginInstallError.unsupportedInput
        }
    }

}
