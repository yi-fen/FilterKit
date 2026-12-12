import Foundation

/// The single installation entry point. Inspected input type selects Native or DPKG;
/// installation provenance is not persisted or used as management evidence.
public struct PluginInstallationService {
    private let inspector: PluginInspector
    private let paths: InjectionPathProvider
    private let deployer: FileDeployer
    private let dpkg: DPKGInstaller
    private let inputStager: AuthorizedInputStager
    private let router: UnifiedInstallRouter

    public init(inspector: PluginInspector = .init(), paths: InjectionPathProvider = .init(),
                deployer: FileDeployer = .init(), dpkg: DPKGInstaller = .init(),
                inputStager: AuthorizedInputStager = .init(),
                router: UnifiedInstallRouter = .init()) {
        self.inspector = inspector; self.paths = paths; self.deployer = deployer
        self.dpkg = dpkg
        self.inputStager = inputStager
        self.router = router
    }

    public func install(_ url: URL, targetBundleIdentifier: String? = nil) throws -> PluginInstallResult {
        let results = install([url], targetBundleIdentifier: targetBundleIdentifier)
        guard let result = results.first else { throw PluginInstallError.unsupportedInput }
        if result.status == .failed { throw PluginInstallError.commandFailed(result.message) }
        return result
    }

    public func install(_ urls: [URL], targetBundleIdentifier: String? = nil) -> [PluginInstallResult] {
        // Preserve picker order while eliminating exact repeated selections before
        // staging, hashing, inspecting, or extracting the same source again.
        var selectedURLPaths = Set<String>()
        let uniqueURLs = urls.filter { selectedURLPaths.insert($0.standardizedFileURL.path).inserted }
        let selectedPaths = Set(uniqueURLs.map { $0.standardizedFileURL.path })
        var seenIdentities = Set<String>()
        var results: [PluginInstallResult] = []

        for url in uniqueURLs {
            if url.pathExtension.lowercased() == "plist" {
                let pairedDylib = url.deletingPathExtension().appendingPathExtension("dylib").standardizedFileURL.path
                if selectedPaths.contains(pairedDylib) { continue }
            }
            var workspacesToRemove: [URL] = []
            var workspaceLeases: [WorkspaceLease] = []
            var stagedDebIntegrityReport: DebianPackageIntegrityReport?
            do {
                let stagedInput = try inputStager.stage(url)
                if let workspace = stagedInput.workspaceURL { workspacesToRemove.append(workspace) }
                if let lease = stagedInput.lease { workspaceLeases.append(lease) }
                let inspections: [PluginInspection]
                if stagedInput.primaryURL.pathExtension.lowercased() == "deb" {
                    // Inspect the authorized snapshot exactly once. Reuse this result
                    // to choose the route instead of asking PluginInspector to parse
                    // the same complete DEB a second time.
                    let integrity = try DebianPackageIntegrityEngine().inspect(stagedInput.primaryURL)
                    stagedDebIntegrityReport = integrity
                    if integrity.classification == .incompletePluginDeb {
                    let extracted = try dpkg.extractIncompletePluginDebComponents(from: stagedInput.primaryURL, integrityReport: integrity)
                    workspacesToRemove.append(extracted.workspaceURL)
                    let components = try extracted.components.map { item -> PluginInspectionComponent in
                        let plistData: Data
                        if let plistURL = item.plistURL,
                           let data = try? Data(contentsOf: plistURL),
                           let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                           let filter = root["Filter"] as? [String: Any], !filter.isEmpty {
                            plistData = data
                        } else {
                            plistData = try NativeFallbackPlistFactory.make(
                                bundleIdentifier: targetBundleIdentifier,
                                dylibName: item.dylibURL.lastPathComponent)
                        }
                        return PluginInspectionComponent(
                            pluginIdentifier: item.dylibURL.deletingPathExtension().lastPathComponent,
                            dylibURL: item.dylibURL, plistURL: item.plistURL, generatedPlist: plistData)
                    }
                    guard let first = components.first else { throw PluginInstallError.unsupportedInput }
                    inspections = [PluginInspection(sourceURL: stagedInput.primaryURL, kind: .deb,
                        route: .nativeFiles, pluginIdentifier: first.pluginIdentifier,
                        dylibURL: first.dylibURL, plistURL: first.plistURL,
                        generatedPlist: first.generatedPlist, workspaceURL: extracted.workspaceURL,
                        additionalComponents: Array(components.dropFirst()),
                        confirmedIncompletePluginDeb: true)]
                    } else if integrity.classification == .completeDeb {
                        inspections = [PluginInspection(
                            sourceURL: stagedInput.primaryURL, kind: .deb, route: .dpkg,
                            pluginIdentifier: stagedInput.primaryURL.deletingPathExtension().lastPathComponent)]
                    } else {
                        throw PluginInstallError.invalidDeb
                    }
                } else {
                    inspections = try inspector.inspectAll(stagedInput.primaryURL,
                        targetBundleIdentifier: targetBundleIdentifier)
                }
                workspacesToRemove.append(contentsOf: inspections.compactMap(\.workspaceURL))
                // Retain an advisory lease from post-inspection through deployment.
                for workspace in inspections.compactMap(\.workspaceURL) {
                    let standardized = workspace.standardizedFileURL
                    guard !workspaceLeases.contains(where: { $0.workspaceURL == standardized }) else { continue }
                    workspaceLeases.append(try WorkspaceLease.acquire(in: standardized))
                }
                for inspection in inspections {
                    let identity = url.standardizedFileURL.path + "|" + inspection.pluginIdentifier
                    guard seenIdentities.insert(identity).inserted else { continue }
                    do {
                        results.append(contentsOf: try install(inspection,
                            targetBundleIdentifier: targetBundleIdentifier,
                            integrityReport: stagedDebIntegrityReport))
                    } catch {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: inspection.pluginIdentifier, message: error.localizedDescription))
                    }
                }
            } catch {
                results.append(PluginInstallResult(status: .failed,
                    pluginIdentifier: url.deletingPathExtension().lastPathComponent,
                    message: error.localizedDescription))
            }
            for workspace in Set(workspacesToRemove.map(\.standardizedFileURL)) {
                if let lease = workspaceLeases.first(where: { $0.workspaceURL == workspace }) {
                    _ = lease.removeWorkspace()
                } else {
                    // Only remove a marked FilterKit workspace after obtaining an
                    // exclusive lease; never bypass an active installer's lock.
                    _ = WorkspaceLease.removeIfExpired(workspace, fileManager: .default,
                        olderThan: 0, now: Date().addingTimeInterval(1))
                }
            }
            withExtendedLifetime(workspaceLeases) {}
        }
        return results
    }

    /// Plugin-source DEBs use the same DPKG execution path as manually selected DEBs.
    public func installDownloaded(_ debURL: URL) throws -> PluginInstallResult {
        try install(debURL, targetBundleIdentifier: nil)
    }

    private func install(_ inspection: PluginInspection, targetBundleIdentifier: String? = nil,
                         integrityReport: DebianPackageIntegrityReport? = nil) throws -> [PluginInstallResult] {
        switch try router.route(for: inspection) {
        case .native:
            guard let dylib = inspection.dylibURL, let plist = inspection.generatedPlist else {
                throw PluginInstallError.unsupportedInput
            }
            let components = [PluginInspectionComponent(pluginIdentifier: inspection.pluginIdentifier,
                dylibURL: dylib, plistURL: inspection.plistURL, generatedPlist: plist)] + inspection.additionalComponents
            return try installNativeBatch(components, successMessage:
                "FilterKit Native 文件部署完成并通过整批事务验证；重新启动目标应用后由 ElleKit 尝试加载。")

        case .dpkg:
            do {
                let receipt = try dpkg.installAuthorizedStage(inspection.sourceURL, integrityReport: integrityReport)
                return [PluginInstallResult(status: .installedByDPKG,
                    pluginIdentifier: receipt.package.identifier,
                    installedPaths: receipt.installedPaths,
                    message: receipt.message,
                    dpkgPackage: receipt.package)]
            } catch let fallback as RootHideConversionFallbackError {
                let stage: UnifiedInstallRouter.FailureStage =
                    fallback.stage == .rootHideConversion ? .rootHideConversion : .convertedArtifactValidation
                guard router.recovery(for: stage) == .nativeFallback else { throw fallback }
                return try installNativeFallback(from: fallback.sourceDebURL,
                    reason: fallback.reason, targetBundleIdentifier: targetBundleIdentifier)
            }

        }
    }

    /// One-way fallback transaction. It consumes the already-authorized DEB
    /// snapshot, extracts once, and deploys extracted files directly without
    /// invoking PluginInspector, the router, conversion, or DPKG again.
    private func installNativeFallback(from debURL: URL, reason: String,
                                       targetBundleIdentifier: String?) throws -> [PluginInstallResult] {
        let extracted = try dpkg.extractNativeFallbackComponents(from: debURL)
        defer { try? FileManager.default.removeItem(at: extracted.workspaceURL) }
        let directory = try paths.resolve()
        let index = DPKGPackageDatabaseIndex()
        var prepared: [(URL, String, Data)] = []
        for dylib in extracted.dylibs {
            let destination = URL(fileURLWithPath: directory.path).appendingPathComponent(dylib.lastPathComponent)
            let plistDestination = URL(fileURLWithPath: directory.path)
                .appendingPathComponent(dylib.deletingPathExtension().lastPathComponent + ".plist")
            for candidate in [destination, plistDestination] {
                switch index.ownership(of: candidate, directory: directory) {
                case .owned(let package):
                    throw PluginInstallError.destinationAlreadyExists(
                        "\(candidate.path)（由 DPKG 包 \(package.identifier) 管理）")
                case .unknown:
                    throw PluginInstallError.commandFailed(
                        "无法确认 DPKG 文件所有权，出于安全考虑停止 Native 降级：\(candidate.path)")
                case .notOwned:
                    break
                }
            }
            let plistURL = dylib.deletingPathExtension().appendingPathExtension("plist")
                .standardizedFileURL
            let plistData: Data
            if FileManager.default.fileExists(atPath: plistURL.path),
               let data = try? Data(contentsOf: plistURL),
               let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let filter = root["Filter"] as? [String: Any], !filter.isEmpty {
                plistData = data
            } else {
                plistData = try NativeFallbackPlistFactory.make(
                    bundleIdentifier: targetBundleIdentifier, dylibName: dylib.lastPathComponent)
            }
            prepared.append((dylib, dylib.deletingPathExtension().lastPathComponent, plistData))
        }

        let components = prepared.map { dylib, identifier, plistData in
            PluginInspectionComponent(pluginIdentifier: identifier, dylibURL: dylib,
                plistURL: dylib.deletingPathExtension().appendingPathExtension("plist"),
                generatedPlist: plistData)
        }
        return try installNativeBatch(components, successMessage:
            "RootHide 转换失败后已执行 Native 降级；\\(reason)；整批文件部署事务通过验证。")
    }

    private func installNativeBatch(_ components: [PluginInspectionComponent],
                                    successMessage: String) throws -> [PluginInstallResult] {
        guard !components.isEmpty else { throw PluginInstallError.unsupportedInput }
        let directory = try paths.resolve()
        let index = DPKGPackageDatabaseIndex()
        var destinationKeys = Set<String>()

        for component in components {
            let dylibDestination = URL(fileURLWithPath: directory.path)
                .appendingPathComponent(component.dylibURL.lastPathComponent).standardizedFileURL
            let plistDestination = URL(fileURLWithPath: directory.path)
                .appendingPathComponent(component.dylibURL.deletingPathExtension().lastPathComponent + ".plist")
                .standardizedFileURL
            for destination in [dylibDestination, plistDestination] {
                guard destinationKeys.insert(destination.path.lowercased()).inserted else {
                    throw PluginInstallError.destinationAlreadyExists("批次内目标文件名冲突：\(destination.path)")
                }
                switch index.ownership(of: destination, directory: directory) {
                case .owned(let package):
                    throw PluginInstallError.destinationAlreadyExists(
                        "\(destination.path)（由 DPKG 包 \(package.identifier) 管理）")
                case .unknown:
                    throw PluginInstallError.commandFailed(
                        "无法确认 DPKG 文件所有权，停止 Native 部署：\(destination.path)")
                case .notOwned:
                    break
                }
            }
        }

        try deployer.preflight(dylibURLs: components.map(\.dylibURL), into: directory)

        var deployed: [[String]] = []
        do {
            for component in components {
                let paths = try deployer.deploy(dylib: component.dylibURL,
                    plistData: component.generatedPlist, into: directory)
                guard paths.count == 2 else { throw PluginInstallError.fileVerificationFailed(component.pluginIdentifier) }
                deployed.append(paths)
            }
        } catch {
            var rollbackErrors: [String] = []
            for paths in deployed.reversed() {
                do { try deployer.remove(installedPaths: paths, from: directory) }
                catch { rollbackErrors.append(error.localizedDescription) }
            }
            if rollbackErrors.isEmpty { throw error }
            throw PluginInstallError.commandFailed(
                "Native 批量部署失败：\(error.localizedDescription)；回滚错误：\(rollbackErrors.joined(separator: "；"))")
        }

        return zip(components, deployed).map { component, installedPaths in
            PluginInstallResult(status: .deployed, pluginIdentifier: component.pluginIdentifier,
                installedPaths: installedPaths, message: successMessage)
        }
    }

}
