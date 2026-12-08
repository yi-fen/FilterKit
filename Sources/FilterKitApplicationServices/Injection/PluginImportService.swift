import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction

public struct PluginImportService: PluginImportInspecting {
    private let files: any PluginFileAccessing
    private let deployment: any InjectionDeploymentProviding
    private let packageInstaller: any PackageInstalling
    private let archiveReader: any PluginArchiveReading

    public init(files: any PluginFileAccessing, deployment: any InjectionDeploymentProviding,
                packageInstaller: any PackageInstalling, archiveReader: any PluginArchiveReading) {
        self.files = files; self.deployment = deployment; self.packageInstaller = packageInstaller; self.archiveReader = archiveReader
    }

    public func inspect(_ request: PluginImportRequest) async throws -> PluginImportInspection {
        let bundleID = request.targetBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { throw PluginImportError.targetBundleIdentifierMissing }
        let ext = request.fileURL.pathExtension.lowercased()
        switch ext {
        case "deb":
            let magic = try files.readPrefix(request.fileURL, count: 8)
            guard magic == Data("!<arch>\n".utf8) else { throw PluginImportError.invalidDebArchive }
            return PluginImportInspection(kind: .deb, sourceURL: request.fileURL, disposition: .packageManagerInstall,
                pluginIdentifier: request.fileURL.deletingPathExtension().lastPathComponent,
                readiness: .packageManagerRequired,
                message: "DEB must be installed by APT/DPKG. FilterKit will not extract or copy package payload files.")
        case "zip":
            let staged = try archiveReader.stagePluginArchives(request.fileURL)
            guard staged.count == 1, let payload = staged.first else {
                if let workspace = staged.first?.workspaceURL { files.removeTemporaryWorkspace(at: workspace) }
                throw PluginImportError.unsupportedFileType
            }
            var keepWorkspace = false
            defer { if !keepWorkspace { files.removeTemporaryWorkspace(at: payload.workspaceURL) } }
            try validateMachO(readPrefixFromDisk(payload.dylibURL, count: 4))
            let filterData: Data
            if let plistURL = payload.plistURL {
                filterData = try validatedFilter(Data(contentsOf: plistURL, options: [.mappedIfSafe]))
            } else {
                filterData = try generatedFilter(targetBundleIdentifier: bundleID)
            }
            keepWorkspace = true
            return PluginImportInspection(kind: .zip, sourceURL: request.fileURL, disposition: .manualInjection,
                pluginIdentifier: URL(fileURLWithPath: payload.dylibFilename).deletingPathExtension().lastPathComponent,
                dylibURL: payload.dylibURL, filterURL: payload.plistURL, generatedFilterData: filterData, readiness: .readyForDeployment,
                message: payload.plistURL == nil ? "ZIP contains one dylib only; generated a same-basename plist scoped to the selected application." : "ZIP contains a matching dylib/plist pair; validated and prepared for manual deployment.")
        case "plist":
            let data = try files.read(request.fileURL)
            let filter = try validatedFilter(data)
            let sibling = request.fileURL.deletingPathExtension().appendingPathExtension("dylib")
            guard files.fileExists(sibling) else {
                throw PluginImportError.invalidFilterPlist("Matching dylib was not found beside the selected plist.")
            }
            try validateMachO(files.readPrefix(sibling, count: 4))
            return PluginImportInspection(kind: .filterPlist, sourceURL: request.fileURL, disposition: .manualInjection,
                pluginIdentifier: sibling.deletingPathExtension().lastPathComponent, dylibURL: sibling,
                filterURL: request.fileURL, generatedFilterData: filter, readiness: .readyForDeployment,
                message: "Dylib and target-scoped filter configuration were recognized. Privileged deployment still requires a verified helper.")
        case "dylib":
            try validateMachO(files.readPrefix(request.fileURL, count: 4))
            let sibling = request.fileURL.deletingLastPathComponent().appendingPathComponent(request.fileURL.deletingPathExtension().lastPathComponent + ".plist")
            let filterData: Data
            if files.fileExists(sibling) {
                filterData = try validatedFilter(files.read(sibling))
            } else {
                filterData = try generatedFilter(targetBundleIdentifier: bundleID)
            }
            return PluginImportInspection(kind: .dylib, sourceURL: request.fileURL, disposition: .manualInjection,
                pluginIdentifier: request.fileURL.deletingPathExtension().lastPathComponent,
                dylibURL: request.fileURL, filterURL: files.fileExists(sibling) ? sibling : nil,
                generatedFilterData: filterData, readiness: .readyForDeployment,
                message: files.fileExists(sibling) ? "Existing filter is valid for the selected application." : "No plist found; generated a minimal Filter.Bundles rule limited to the selected application.")
        default: throw PluginImportError.unsupportedFileType
        }
    }

    public func execute(_ inspection: PluginImportInspection, targetBundleIdentifier: String) async -> InjectionOperationResult {
        defer {
            if inspection.kind == .zip {
                if let dylib = inspection.dylibURL { files.removeTemporary(dylib) }
                if let plist = inspection.filterURL { files.removeTemporary(plist) }
            }
        }
        do {
            switch inspection.disposition {
            case .packageManagerInstall:
                guard inspection.kind == .deb else { return .init(status: .blocked, message: "Invalid package route.") }
                // The caller retains the original URL; package install is a distinct route.
                let receipt = try await packageInstaller.installDeb(at: inspection.sourceURL)
                return .init(status: .delegatedToPackageManager, message: receipt, pluginIdentifier: inspection.pluginIdentifier)
            case .manualInjection:
                guard let dylib = inspection.dylibURL, let filter = inspection.generatedFilterData else {
                    return .init(status: .blocked, message: "Import plan is incomplete.")
                }
                let receipt = try await deployment.deploy(dylib: dylib, filterData: filter, targetBundleIdentifier: targetBundleIdentifier)
                return .init(status: .deployed, message: receipt, pluginIdentifier: inspection.pluginIdentifier)
            case .unsupported:
                return .init(status: .blocked, message: "Unsupported import route.")
            }
        } catch {
            return .init(status: .blocked, message: "Operation blocked: \(error)", pluginIdentifier: inspection.pluginIdentifier)
        }
    }

    private func readPrefixFromDisk(_ url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: max(0, count)) ?? Data()
    }

    private func generatedFilter(targetBundleIdentifier: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": [targetBundleIdentifier]]], format: .xml, options: 0)
    }

    private func validatedFilter(_ data: Data) throws -> Data {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any], !filter.isEmpty else {
            throw PluginImportError.invalidFilterPlist("Expected a valid property list containing a non-empty Filter dictionary.")
        }
        // Preserve the vendor's complete filter semantics (Bundles, Executables, Classes, Mode, etc.).
        // Dedicated/Extended associations are FilterKit metadata and are not rewritten into vendor files here.
        return data
    }

    private func validateMachO(_ data: Data) throws {
        guard data.count >= 4 else { throw PluginImportError.invalidMachO }
        let magic = Array(data.prefix(4))
        let valid: [[UInt8]] = [[0xFE,0xED,0xFA,0xCE], [0xCE,0xFA,0xED,0xFE],
                                [0xFE,0xED,0xFA,0xCF], [0xCF,0xFA,0xED,0xFE],
                                [0xCA,0xFE,0xBA,0xBE], [0xBE,0xBA,0xFE,0xCA],
                                [0xCA,0xFE,0xBA,0xBF], [0xBF,0xBA,0xFE,0xCA]]
        guard valid.contains(magic) else { throw PluginImportError.invalidMachO }
    }
}
