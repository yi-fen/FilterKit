import Foundation

public struct DpkgInventoryScanner: Sendable {
    public init() {}

    public func scan(databaseDirectories: [URL], jailbreakRoot: URL? = nil,
                     rootHidePathTranslator: (@Sendable (String) -> String?)? = nil,
                     fileManager: FileManager = .default,
                     fileExists: (@Sendable (String) -> Bool)? = nil)
        -> (packages: [DiscoveredPluginPackage], warnings: [String], complete: Bool) {
        let pathMapper = JailbreakPackagePathMapper(jailbreakRoot: jailbreakRoot, rootHidePathTranslator: rootHidePathTranslator)
        let fm = SendableFileManager(fileManager)
        let pathExists: @Sendable (String) -> Bool = fileExists ?? { fm.fileManager.fileExists(atPath: $0) }
        var warnings: [String] = []
        var result: [String: DiscoveredPluginPackage] = [:]
        var readableDatabases = 0
        var seenDatabases = Set<String>()
        for rawDatabase in databaseDirectories {
            let database = rawDatabase.resolvingSymlinksInPath().standardizedFileURL
            guard seenDatabases.insert(database.path).inserted else { continue }
            let statusURL = database.appendingPathComponent("status")
            guard let statusData = try? Data(contentsOf: statusURL),
                  let statusText = String(data: statusData, encoding: .utf8) else { continue }
            readableDatabases += 1
            let parsedRecords = DpkgStatusParser.parse(statusText)
            let paragraphCount = statusText.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            if paragraphCount != parsedRecords.count {
                warnings.append("DPKG status 存在无法解析的 package stanza：\(statusURL.path)")
            }
            if parsedRecords.contains(where: { !$0.statusIsValid }) {
                warnings.append("DPKG status 含有不完整或未知的 Status 字段：\(statusURL.path)")
            }
            if Set(parsedRecords.map(\.package)).count != parsedRecords.count {
                warnings.append("DPKG status 出现重复 Package 标识：\(statusURL.path)")
            }
            let records = parsedRecords.filter(\.isInstalled)
            guard !records.isEmpty else { continue }
            for record in records {
                let infoDirectory = database.appendingPathComponent("info", isDirectory: true)
                guard let listURL = resolveListURL(package: record, infoDirectory: infoDirectory, fileManager: fileManager),
                      let listData = try? Data(contentsOf: listURL),
                      let listText = String(data: listData, encoding: .utf8) else {
                    warnings.append("软件包 \(record.package) 缺少可读取的 dpkg 文件清单（含 Multi-Arch 候选）：\(infoDirectory.path)")
                    continue
                }
                let rawPaths = listText.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if rawPaths.contains(where: { !$0.hasPrefix("/") || $0.contains("/../") }) {
                    warnings.append("软件包 \(record.package) 的 .list 文件包含非法路径：\(listURL.path)")
                }
                let paths = rawPaths.filter { $0.hasPrefix("/") && !$0.contains("/../") }
                    .map { pathMapper.physicalPath(for: $0) }
                let components = Dictionary(paths.compactMap { Self.component(for: $0, fileExists: pathExists) }.map { ($0.path, $0) },
                    uniquingKeysWith: { first, _ in first }).values.sorted { $0.path < $1.path }
                for component in components where (component.isInjectionLibrary || component.kind == .filterPlist) && component.presence == .missing {
                    warnings.append("DPKG 软件包组件在磁盘上缺失：\(component.path)")
                }
                let injectionCandidate = components.contains { component in
                    component.kind == .dynamicLibrary && Self.isInjectionPath(component.path)
                        || component.kind == .filterPlist
                }
                guard injectionCandidate else { continue }
                let fields = record.fields
                result[record.package] = DiscoveredPluginPackage(
                    packageIdentifier: record.package,
                    name: fields["Name"] ?? record.package,
                    version: record.version,
                    architecture: fields["Architecture"], maintainer: fields["Maintainer"],
                    description: fields["Description"], status: record.status,
                    components: components, isInjectionCandidate: true, databaseRoot: database.path)
            }
        }
        if readableDatabases == 0 {
            warnings.append("未找到可读取的 DPKG status 数据库；本轮不能判断插件包是否已卸载。")
        }
        return (result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, warnings, readableDatabases > 0 && warnings.isEmpty)
    }

    private func resolveListURL(package: DpkgPackageRecord, infoDirectory: URL, fileManager: FileManager) -> URL? {
        let exact = infoDirectory.appendingPathComponent(package.package + ".list")
        if fileManager.fileExists(atPath: exact.path) { return exact }
        if let architecture = package.fields["Architecture"], !package.package.contains(":" ) {
            let qualified = infoDirectory.appendingPathComponent(package.package + ":" + architecture + ".list")
            if fileManager.fileExists(atPath: qualified.path) { return qualified }
        }
        guard let entries = try? fileManager.contentsOfDirectory(at: infoDirectory,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return nil }
        let candidates = entries.filter { url in
            guard url.pathExtension == "list" else { return false }
            let stem = url.deletingPathExtension().lastPathComponent
            return stem.hasPrefix(package.package + ":")
        }
        if let architecture = package.fields["Architecture"],
           let exactArchitecture = candidates.first(where: { $0.deletingPathExtension().lastPathComponent == package.package + ":" + architecture }) {
            return exactArchitecture
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func component(for path: String, fileExists: @Sendable (String) -> Bool) -> PluginComponent? {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let pathParts = path.split(separator: "/").map(String.init)
        let kind: PluginComponentKind
        if ext == "dylib" {
            kind = .dynamicLibrary
        } else if ext == "plist" {
            guard isInjectionPath(path) else { return nil }
            kind = .filterPlist
        } else if let framework = pathParts.first(where: { $0.lowercased().hasSuffix(".framework") }) {
            let frameworkPath = "/" + (Array(pathParts.prefix(while: { $0 != framework })) + [framework]).joined(separator: "/")
            return PluginComponent(path: frameworkPath, kind: .framework,
                presence: fileExists(frameworkPath) ? .present : .missing)
        } else if let bundle = pathParts.first(where: { part in part.lowercased().hasSuffix(".bundle") || part.lowercased().hasSuffix(".appex") }) {
            let bundlePath = "/" + (Array(pathParts.prefix(while: { $0 != bundle })) + [bundle]).joined(separator: "/")
            return PluginComponent(path: bundlePath, kind: .bundle,
                presence: fileExists(bundlePath) ? .present : .missing)
        } else {
            switch ext {
            case "framework": kind = .framework
            case "bundle", "appex": kind = .bundle
            case "":
                if path.contains("/bin/") || path.contains("/sbin/") { kind = .executable } else { kind = .resource }
            default: kind = .resource
            }
        }
        let presence: PluginComponentPresence
        if kind == .resource || kind == .other { presence = .unknown }
        else { presence = fileExists(path) ? .present : .missing }
        return PluginComponent(path: path, kind: kind, presence: presence)
    }

    private static func isInjectionPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains("/usr/lib/tweakinject/") || lower.contains("/library/mobilesubstrate/dynamiclibraries/")
    }
}
