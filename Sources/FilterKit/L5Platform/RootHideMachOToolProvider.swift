import Foundation

/// Resolves cctools from the active bootstrap first, then materializes the
/// arm64 tools shipped with FilterKit as a fallback for RootHide conversion.
public struct RootHideMachOToolProvider {
    private let commands: SystemCommandProvider
    private let fileManager: FileManager

    public init(commands: SystemCommandProvider = .init(), fileManager: FileManager = .default) {
        self.commands = commands
        self.fileManager = fileManager
    }

    public func candidates(named name: String) throws -> [String] {
        let system = commands.candidates(named: name).filter { fileManager.isExecutableFile(atPath: $0) }
        if !system.isEmpty { return system }
        guard name == "otool" || name == "install_name_tool",
              let resource = Bundle.module.url(forResource: name, withExtension: nil) else { return [] }
        let directory = fileManager.temporaryDirectory.appendingPathComponent("FilterKit-RootHide-cctools", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        if !fileManager.fileExists(atPath: destination.path) {
            try fileManager.copyItem(at: resource, to: destination)
        }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        return [destination.path]
    }
}
