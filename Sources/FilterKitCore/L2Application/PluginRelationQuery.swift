import Foundation

/// Read-only relation projection shared by the application and plugin screens.
public enum PluginRelationQuery {
    public static func relations(for plugin: Plugin) throws -> Set<PluginApplicationRelation> {
        try OriginalFilterRelationParser.relations(for: plugin)
    }

    public static func plugins(for application: InstalledApplication, from plugins: [Plugin]) -> [Plugin] {
        plugins.filter { plugin in
            guard plugin.isInstalled else { return false }
            return OriginalFilterRelationParser.relationsBestEffort(for: plugin)
                .contains { $0.bundleIdentifier.caseInsensitiveCompare(application.bundleIdentifier) == .orderedSame }
        }
    }

    public static func applications(for plugin: Plugin, from applications: [InstalledApplication]) -> [InstalledApplication] {
        guard plugin.isInstalled else { return [] }
        let ids = OriginalFilterRelationParser.relationsBestEffort(for: plugin).map(\.bundleIdentifier)
        return applications.filter { app in
            ids.contains { $0.caseInsensitiveCompare(app.bundleIdentifier) == .orderedSame }
        }
    }
}
