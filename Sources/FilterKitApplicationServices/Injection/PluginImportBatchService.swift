import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction

/// Normalizes multi-select and ZIP inputs into one basename-matched plugin batch.
/// Each plugin is deployed independently; a failed item does not erase prior successes.
public struct PluginImportBatchService: PluginImportBatchInspecting {
    private let files: any PluginFileAccessing
    private let deployment: any InjectionDeploymentProviding
    private let packageInstaller: any PackageInstalling
    private let archiveReader: any PluginArchiveReading

    public init(files: any PluginFileAccessing, deployment: any InjectionDeploymentProviding,
                packageInstaller: any PackageInstalling, archiveReader: any PluginArchiveReading) {
        self.files = files; self.deployment = deployment; self.packageInstaller = packageInstaller; self.archiveReader = archiveReader
    }

    public func inspectBatch(_ requests: [PluginImportRequest]) async throws -> PluginImportBatchInspection {
        guard !requests.isEmpty else { throw PluginImportError.unsupportedFileType }
        let target = requests[0].targetBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, requests.allSatisfy({ $0.targetBundleIdentifier == requests[0].targetBundleIdentifier }) else {
            throw PluginImportError.targetBundleIdentifierMissing
        }

        struct Candidate { let name: String; let url: URL; let filter: Data? }
        var candidates: [Candidate] = []
        var stagedURLs: [URL] = []
        var keepStaged = false
        defer {
            if !keepStaged {
                let workspaces = Set(stagedURLs.map { $0.deletingLastPathComponent() })
                for workspace in workspaces { files.removeTemporaryWorkspace(at: workspace) }
            }
        }
        var standalonePlists: [String: Data] = [:]
        var seenDebs: [URL] = []

        for request in requests {
            switch request.fileURL.pathExtension.lowercased() {
            case "zip":
                let stagedPayloads = try archiveReader.stagePluginArchives(request.fileURL)
                for payload in stagedPayloads {
                    stagedURLs.append(payload.dylibURL)
                    try Self.validateMachO(try files.readPrefix(payload.dylibURL, count: 4))
                    let filter = try payload.plistURL.map { try Self.validatedFilter(files.read($0)) } ?? Self.generatedFilter(target)
                    candidates.append(Candidate(name: payload.dylibFilename, url: payload.dylibURL, filter: filter))
                }
            case "dylib":
                // Only inspect the Mach-O magic. Reading the complete dylib here needlessly
                // duplicates potentially large binaries in memory before deployment.
                try Self.validateMachO(try files.readPrefix(request.fileURL, count: 4))
                candidates.append(Candidate(name: request.fileURL.lastPathComponent, url: request.fileURL, filter: nil))
            case "plist":
                let data = try Self.validatedFilter(files.read(request.fileURL))
                let name = request.fileURL.deletingPathExtension().lastPathComponent + ".dylib"
                guard standalonePlists[name] == nil else { throw PluginImportError.invalidFilterPlist("Duplicate plist basename.") }
                standalonePlists[name] = data
            case "deb":
                let magic = try files.readPrefix(request.fileURL, count: 8)
                guard magic == Data("!<arch>\n".utf8) else { throw PluginImportError.invalidDebArchive }
                seenDebs.append(request.fileURL)
            default: throw PluginImportError.unsupportedFileType
            }
        }

        // A DEB batch is deliberately isolated from manual payloads; never mix package-manager
        // ownership transactions with direct injection in one user operation.
        guard seenDebs.isEmpty || (seenDebs.count == requests.count) else { throw PluginImportError.unsupportedFileType }
        if !seenDebs.isEmpty {
            let items = seenDebs.map { url in
                PluginImportInspection(kind: .deb, sourceURL: url, disposition: .packageManagerInstall,
                    pluginIdentifier: url.deletingPathExtension().lastPathComponent, readiness: .packageManagerRequired,
                    message: "APT/DPKG installation")
            }
            return PluginImportBatchInspection(targetBundleIdentifier: target, inspections: items)
        }

        var byName: [String: Candidate] = [:]
        for candidate in candidates {
            let key = candidate.name.lowercased()
            guard byName[key] == nil else { throw PluginImportError.invalidFilterPlist("Duplicate dylib basename; refusing ambiguous overwrite.") }
            byName[key] = candidate
        }
        for plistName in standalonePlists.keys where byName[plistName.lowercased()] == nil {
            throw PluginImportError.invalidFilterPlist("Orphan plist without matching dylib: \(plistName)")
        }
        guard !byName.isEmpty else { throw PluginImportError.unsupportedFileType }

        var inspections: [PluginImportInspection] = []
        for candidate in byName.values.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let base = URL(fileURLWithPath: candidate.name).deletingPathExtension().lastPathComponent
            let filterData: Data
            if let embeddedOrGenerated = candidate.filter { filterData = embeddedOrGenerated }
            else if let selected = standalonePlists[candidate.name] { filterData = selected }
            else {
                let sibling = candidate.url.deletingLastPathComponent().appendingPathComponent(base + ".plist")
                if files.fileExists(sibling) { filterData = try Self.validatedFilter(files.read(sibling)) }
                else { filterData = try Self.generatedFilter(target) }
            }
            inspections.append(PluginImportInspection(kind: .dylib, sourceURL: candidate.url,
                disposition: .manualInjection, pluginIdentifier: base, dylibURL: candidate.url,
                generatedFilterData: filterData, readiness: .readyForDeployment, message: "Ready"))
        }
        keepStaged = true
        return PluginImportBatchInspection(targetBundleIdentifier: target, inspections: inspections)
    }

    public func executeBatch(_ batch: PluginImportBatchInspection) async -> PluginImportBatchResult {
        var results: [InjectionOperationResult] = []
        for inspection in batch.inspections {
            do {
                switch inspection.disposition {
                case .packageManagerInstall:
                    let receipt = try await packageInstaller.installDeb(at: inspection.sourceURL)
                    results.append(.init(status: .delegatedToPackageManager, message: receipt, pluginIdentifier: inspection.pluginIdentifier))
                case .manualInjection:
                    guard let dylib = inspection.dylibURL, let filter = inspection.generatedFilterData else {
                        throw PluginImportError.importServiceUnavailable
                    }
                    let receipt = try await deployment.deploy(dylib: dylib, filterData: filter, targetBundleIdentifier: batch.targetBundleIdentifier)
                    results.append(.init(status: .deployed, message: receipt, pluginIdentifier: inspection.pluginIdentifier))
                case .unsupported:
                    results.append(.init(status: .blocked, message: "Unsupported", pluginIdentifier: inspection.pluginIdentifier))
                }
            } catch {
                results.append(.init(status: .blocked, message: String(describing: error), pluginIdentifier: inspection.pluginIdentifier))
            }
        }
        // Each ZIP has one UUID workspace shared by its extracted entries. Clean each workspace
        // exactly once after every plugin in the batch has finished deploying.
        let workspaces = Set(batch.inspections.compactMap { item -> URL? in
            guard let url = item.dylibURL, url.path.contains("/FilterKitImport/") else { return nil }
            return url.deletingLastPathComponent()
        })
        for workspace in workspaces { files.removeTemporaryWorkspace(at: workspace) }
        return PluginImportBatchResult(results: results)
    }

    private static func generatedFilter(_ bundleID: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": [bundleID]]], format: .xml, options: 0)
    }
    private static func validatedFilter(_ data: Data) throws -> Data {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any], !filter.isEmpty else {
            throw PluginImportError.invalidFilterPlist("Invalid Filter dictionary.")
        }
        return data
    }
    private static func validateMachO(_ data: Data) throws {
        let magic = Array(data.prefix(4))
        let valid: [[UInt8]] = [[0xFE,0xED,0xFA,0xCE],[0xCE,0xFA,0xED,0xFE],[0xFE,0xED,0xFA,0xCF],[0xCF,0xFA,0xED,0xFE],[0xCA,0xFE,0xBA,0xBE],[0xBE,0xBA,0xFE,0xCA],[0xCA,0xFE,0xBA,0xBF],[0xBF,0xBA,0xFE,0xCA]]
        guard valid.contains(magic) else { throw PluginImportError.invalidMachO }
    }
}
