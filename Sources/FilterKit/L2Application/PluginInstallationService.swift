import Foundation

/// The single installation entry point. Inspected input type selects Native or DPKG;
/// installation provenance is not persisted or used as management evidence.
public struct PluginInstallationService {
    private let inspector: PluginInspector
    private let paths: InjectionPathProvider
    private let nativeExecutor: NativeDeploymentExecutor
    private let dpkg: DPKGInstaller

    public init(inspector: PluginInspector = .init(), paths: InjectionPathProvider = .init(),
                deployer: FileDeployer = .init(), dpkg: DPKGInstaller = .init()) {
        self.inspector = inspector; self.paths = paths
        self.nativeExecutor = NativeDeploymentExecutor(deployer: deployer)
        self.dpkg = dpkg
    }

    public func install(_ url: URL, targetBundleIdentifier: String? = nil) throws -> PluginInstallResult {
        let results = install([url], targetBundleIdentifier: targetBundleIdentifier)
        guard let result = results.first else { throw PluginInstallError.unsupportedInput }
        if result.status == .failed { throw PluginInstallError.commandFailed(result.message) }
        return result
    }

    public func install(_ urls: [URL], targetBundleIdentifier: String? = nil) -> [PluginInstallResult] {
        let stagedInputs: StagedAuthorizedInputs
        do {
            stagedInputs = try AuthorizedInputStager().stage(urls)
        } catch {
            return [PluginInstallResult(status: .failed,
                pluginIdentifier: "所选文件", message: error.localizedDescription)]
        }
        defer { try? FileManager.default.removeItem(at: stagedInputs.workspaceURL) }

        let selectedURLs = stagedInputs.urls
        let selectedPaths = Set(selectedURLs.map { $0.standardizedFileURL.path })
        var inspections: [PluginInspection] = []
        var workspaces: [URL] = []
        var results: [PluginInstallResult] = []
        defer { for workspace in workspaces { try? FileManager.default.removeItem(at: workspace) } }

        // Complete format inspection for the whole selection before performing any
        // privileged write. This prevents a late malformed ZIP member from being
        // discovered only after earlier selected items have already been deployed.
        for url in selectedURLs {
            if url.pathExtension.lowercased() == "plist" {
                let pairedDylib = url.deletingPathExtension().appendingPathExtension("dylib").standardizedFileURL.path
                if selectedPaths.contains(pairedDylib) { continue }
            }
            do {
                let found = try inspector.inspectAll(url, targetBundleIdentifier: targetBundleIdentifier)
                inspections.append(contentsOf: found)
                workspaces.append(contentsOf: found.compactMap(\.workspaceURL))
            } catch {
                results.append(PluginInstallResult(status: .failed,
                    pluginIdentifier: url.deletingPathExtension().lastPathComponent,
                    message: error.localizedDescription))
            }
        }

        var seenNative: [String: [(URL, Data)]] = [:]
        var seenNativeDestinations: [String: String] = [:]
        var seenDeb: [String: [URL]] = [:]
        // One persona-99 identity and ElleKit-directory preflight per user install
        // task, not once per Dylib in a ZIP or multi-selection.
        var nativePreparationAttempted = false
        var nativePrepared: PreparedNativeDeployment?
        var nativePreparationError: Error?
        for inspection in inspections {
            switch inspection.route {
            case .nativeFiles:
                guard let dylib = inspection.dylibURL, let plist = inspection.generatedPlist else {
                    results.append(PluginInstallResult(status: .failed,
                        pluginIdentifier: inspection.pluginIdentifier,
                        message: PluginInstallError.unsupportedInput.localizedDescription))
                    continue
                }
                let components = [PluginInspectionComponent(pluginIdentifier: inspection.pluginIdentifier,
                    dylibURL: dylib, plistURL: inspection.plistURL, generatedPlist: plist)] + inspection.additionalComponents

                // Preflight the complete ZIP component set before the first privileged
                // write. Exact duplicates are skipped; any conflicting destination
                // aborts this source archive without publishing a partial subset.
                var candidates: [(component: PluginInspectionComponent, identity: String, destinationKey: String)] = []
                var batchIdentities: [String: [(URL, Data)]] = [:]
                var batchDestinations: [String: String] = [:]
                var batchDuplicates: [PluginInspectionComponent] = []
                var preflightFailure: String?
                for component in components {
                    do {
                        let fingerprint = try Self.contentFingerprint(component.dylibURL)
                        let configFingerprint = Self.dataFingerprint(component.generatedPlist)
                        let identity = "\(fingerprint):\(configFingerprint)"
                        var duplicateOfCommittedItem = false
                        for (priorURL, priorPlist) in (seenNative[identity] ?? []) where priorPlist == component.generatedPlist {
                            if try Self.filesEqual(priorURL, component.dylibURL) {
                                duplicateOfCommittedItem = true
                                break
                            }
                        }
                        if duplicateOfCommittedItem {
                            results.append(PluginInstallResult(status: .skippedDuplicate,
                                pluginIdentifier: component.pluginIdentifier,
                                message: "与本次安装任务中已成功处理的 Dylib + Plist 完全相同，已跳过重复部署。"))
                            continue
                        }
                        var duplicateInsideBatch = false
                        for (priorURL, priorPlist) in (batchIdentities[identity] ?? []) where priorPlist == component.generatedPlist {
                            if try Self.filesEqual(priorURL, component.dylibURL) {
                                duplicateInsideBatch = true
                                break
                            }
                        }
                        if duplicateInsideBatch {
                            batchDuplicates.append(component)
                            continue
                        }

                        let destinationKey = component.dylibURL.lastPathComponent.lowercased()
                        if let old = seenNativeDestinations[destinationKey], old != identity
                            || (batchDestinations[destinationKey] != nil && batchDestinations[destinationKey] != identity) {
                            preflightFailure = "本批次存在同名 Dylib，但文件内容或 Plist 配置不同；为避免覆盖已有插件，整批停止。"
                            break
                        }
                        batchDestinations[destinationKey] = identity
                        batchIdentities[identity, default: []].append((component.dylibURL, component.generatedPlist))
                        candidates.append((component, identity, destinationKey))
                    } catch {
                        preflightFailure = "组件预检失败（\(component.pluginIdentifier)）：\(error.localizedDescription)"
                        break
                    }
                }

                if let preflightFailure {
                    for candidate in candidates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: candidate.component.pluginIdentifier,
                            message: "ZIP 批次未开始部署：\(preflightFailure)"))
                    }
                    for duplicate in batchDuplicates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: duplicate.pluginIdentifier,
                            message: "ZIP 批次未开始部署：\(preflightFailure)"))
                    }
                    if candidates.isEmpty && batchDuplicates.isEmpty {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: inspection.pluginIdentifier, message: preflightFailure))
                    }
                    continue
                }
                guard !candidates.isEmpty else {
                    for duplicate in batchDuplicates {
                        results.append(PluginInstallResult(status: .skippedDuplicate,
                            pluginIdentifier: duplicate.pluginIdentifier,
                            message: "与同一 ZIP 中已成功部署的相同组件重复，已跳过。"))
                    }
                    continue
                }

                if !nativePreparationAttempted {
                    nativePreparationAttempted = true
                    do {
                        let directory = try paths.resolve()
                        nativePrepared = try nativeExecutor.prepare(into: directory)
                    } catch { nativePreparationError = error }
                }
                guard let prepared = nativePrepared else {
                    let reason = nativePreparationError?.localizedDescription
                        ?? PluginInstallError.injectionDirectoryUnavailable.localizedDescription
                    for candidate in candidates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: candidate.component.pluginIdentifier, message: reason))
                    }
                    for duplicate in batchDuplicates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: duplicate.pluginIdentifier,
                            message: "Native 批次未能启动，重复组件也未部署：\(reason)"))
                    }
                    continue
                }

                do {
                    // DPKG ownership is checked for every target before the first
                    // component is published, so a package-owned collision cannot
                    // leave earlier ZIP members installed.
                    let dpkgIndex = DPKGPackageDatabaseIndex()
                    for candidate in candidates {
                        let target = URL(fileURLWithPath: prepared.directory.path)
                            .appendingPathComponent(candidate.component.dylibURL.lastPathComponent)
                        if let package = dpkgIndex.packageOwning(dylibURL: target, directory: prepared.directory) {
                            throw PluginInstallError.destinationAlreadyExists(
                                "\(target.path)（由 DPKG 包 \(package.identifier) 管理）")
                        }
                    }

                    let receipts = try NativeBatchTransaction.execute(
                        candidates,
                        deploy: { candidate in
                            try nativeExecutor.deploy(dylib: candidate.component.dylibURL,
                                plistData: candidate.component.generatedPlist, using: prepared)
                        },
                        isNew: { !$0.wasAlreadyPresent },
                        rollback: { receipt in
                            try nativeExecutor.rollback(installedPaths: receipt.installedPaths, using: prepared)
                        })

                    for duplicate in batchDuplicates {
                        results.append(PluginInstallResult(status: .skippedDuplicate,
                            pluginIdentifier: duplicate.pluginIdentifier,
                            message: "与同一 ZIP 中已成功部署的相同组件重复，已跳过。"))
                    }
                    for (candidate, receipt) in zip(candidates, receipts) {
                        let result = PluginInstallResult(
                            status: receipt.wasAlreadyPresent ? .skippedDuplicate : .deployed,
                            pluginIdentifier: candidate.component.pluginIdentifier,
                            installedPaths: receipt.installedPaths,
                            message: receipt.wasAlreadyPresent
                                ? "目标目录中已存在完全一致的组件，已跳过重复部署。"
                                : "Native 组件部署完成并通过文件验证。")
                        results.append(result)
                        seenNativeDestinations[candidate.destinationKey] = candidate.identity
                        seenNative[candidate.identity, default: []].append(
                            (candidate.component.dylibURL, candidate.component.generatedPlist))
                    }
                } catch {
                    for candidate in candidates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: candidate.component.pluginIdentifier,
                            message: "ZIP/Native 批次失败：\(error.localizedDescription)"))
                    }
                    for duplicate in batchDuplicates {
                        results.append(PluginInstallResult(status: .failed,
                            pluginIdentifier: duplicate.pluginIdentifier,
                            message: "ZIP/Native 批次失败，重复组件未部署：\(error.localizedDescription)"))
                    }
                }

            case .dpkg:
                do {
                    let fingerprint = try Self.contentFingerprint(inspection.sourceURL)
                    let prior = seenDeb[fingerprint] ?? []
                    var isDuplicate = false
                    for priorURL in prior where try Self.filesEqual(priorURL, inspection.sourceURL) {
                        isDuplicate = true
                        break
                    }
                    guard !isDuplicate else {
                        results.append(PluginInstallResult(status: .skippedDuplicate,
                            pluginIdentifier: inspection.pluginIdentifier,
                            message: "与本次选择中已处理的 DEB 内容完全相同，已跳过重复安装。"))
                        continue
                    }
                    seenDeb[fingerprint, default: []].append(inspection.sourceURL)
                    let receipt = try dpkg.install(inspection.sourceURL)
                    results.append(PluginInstallResult(status: .installedByDPKG,
                        pluginIdentifier: receipt.package.identifier,
                        installedPaths: receipt.installedPaths,
                        message: receipt.message,
                        dpkgPackage: receipt.package))
                } catch {
                    results.append(PluginInstallResult(status: .failed,
                        pluginIdentifier: inspection.pluginIdentifier, message: error.localizedDescription))
                }

            case nil:
                results.append(PluginInstallResult(status: .failed,
                    pluginIdentifier: inspection.pluginIdentifier,
                    message: PluginInstallError.unsupportedInput.localizedDescription))
            }
        }
        return results
    }

    /// Streaming non-cryptographic fingerprint used only to suppress repeated work
    /// inside one selection batch. It is never used for trust, package ownership,
    /// overwrite authorization, or persisted plugin identity.
    private static func contentFingerprint(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash: UInt64 = 14695981039346656037
        var count: UInt64 = 0
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            count += UInt64(chunk.count)
            for byte in chunk {
                hash ^= UInt64(byte)
                hash &*= 1099511628211
            }
        }
        return String(format: "%016llx:%llu", hash, count)
    }

    private static func dataFingerprint(_ data: Data) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in data { hash ^= UInt64(byte); hash &*= 1099511628211 }
        return String(format: "%016llx:%llu", hash, data.count)
    }

    /// Confirms a fingerprint match byte-for-byte, so the non-cryptographic batch
    /// hash can never cause a different plugin/package to be silently suppressed.
    private static func filesEqual(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let left = try FileHandle(forReadingFrom: lhs)
        let right = try FileHandle(forReadingFrom: rhs)
        defer { try? left.close(); try? right.close() }
        while true {
            let a = try left.read(upToCount: 256 * 1024) ?? Data()
            let b = try right.read(upToCount: 256 * 1024) ?? Data()
            if a != b { return false }
            if a.isEmpty { return true }
        }
    }

    /// Plugin-source DEBs use the same DPKG execution path as manually selected DEBs.
    public func installDownloaded(_ debURL: URL) throws -> PluginInstallResult {
        try install(debURL, targetBundleIdentifier: nil)
    }

    private func installNative(dylib: URL, plistData: Data, identifier: String,
                               prepared: PreparedNativeDeployment) throws -> PluginInstallResult {
        let directory = prepared.directory
        let dylibPath = URL(fileURLWithPath: directory.path).appendingPathComponent(dylib.lastPathComponent).standardizedFileURL.path
        let dpkgIndex = DPKGPackageDatabaseIndex()
        if let package = dpkgIndex.packageOwning(
            dylibURL: URL(fileURLWithPath: dylibPath), directory: directory) {
            throw PluginInstallError.destinationAlreadyExists("\(dylibPath)（由 DPKG 包 \(package.identifier) 管理）")
        }
        let receipt = try nativeExecutor.deploy(dylib: dylib, plistData: plistData, using: prepared)
        guard receipt.installedPaths.count >= 2 else { throw PluginInstallError.fileVerificationFailed(directory.path) }
        if receipt.wasAlreadyPresent {
            return PluginInstallResult(status: .skippedDuplicate, pluginIdentifier: identifier,
                installedPaths: receipt.installedPaths,
                message: "ElleKit 目标目录中已存在内容完全一致的 Dylib + Plist，已识别为已安装并跳过重复部署。")
        }
        return PluginInstallResult(status: .deployed, pluginIdentifier: identifier,
            installedPaths: receipt.installedPaths,
            message: "FilterKit Native 文件部署完成并通过文件验证；重新启动目标应用后由 ElleKit 尝试加载。")
    }

}
