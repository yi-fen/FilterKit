import Foundation

public struct PluginRelationControlAuditReport: Codable, Equatable, Sendable {
    public let totalControls: Int
    public let duplicateControlRows: Int
    public let orphanPluginControls: Int
    public let staleRelationControls: Int
    public let malformedBundleIdentifierControls: Int
    public let missingControlRows: Int

    public var isClean: Bool {
        duplicateControlRows == 0 && orphanPluginControls == 0 && staleRelationControls == 0
            && malformedBundleIdentifierControls == 0
    }
}

public struct PluginRelationControlRepairReport: Codable, Equatable, Sendable {
    public let removedRows: Int
    public let remainingRows: Int
}

/// Audits persisted APP↔plugin switch rows against installed plugins and their actual
/// original-Plist + extended relations. Missing rows are intentionally ON by policy;
/// they are reported but not materialized during repair.
public enum PluginRelationControlAuditor {
    public static func audit(
        plugins: [Plugin],
        controls: [PluginApplicationControl]
    ) -> PluginRelationControlAuditReport {
        let pluginByID = Dictionary(plugins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let validKeys = validRelationKeys(plugins: plugins)
        let counts = Dictionary(grouping: controls, by: \.id).mapValues(\.count)
        let duplicateRows = counts.values.reduce(0) { $0 + max(0, $1 - 1) }
        let orphanPlugin = controls.filter { pluginByID[$0.pluginID] == nil }.count
        let staleRelation = controls.filter {
            pluginByID[$0.pluginID] != nil && !validKeys.contains($0.id)
        }.count
        let malformed = controls.filter { !isValidBundleIdentifier($0.bundleIdentifier) }.count
        let persistedKeys = Set(controls.map(\.id))
        let missing = validKeys.subtracting(persistedKeys).count
        return .init(totalControls: controls.count,
                     duplicateControlRows: duplicateRows,
                     orphanPluginControls: orphanPlugin,
                     staleRelationControls: staleRelation,
                     malformedBundleIdentifierControls: malformed,
                     missingControlRows: missing)
    }

    @discardableResult
    public static func repair(
        plugins: [Plugin],
        repository: PluginApplicationControlRepository
    ) async throws -> PluginRelationControlRepairReport {
        let validKeys = validRelationKeys(plugins: plugins)
        let removed = try await repository.reconcile(validRelations: validKeys)
        let after = try await repository.all()
        return .init(removedRows: removed, remainingRows: after.count)
    }

    public static func validRelationKeys(plugins: [Plugin]) -> Set<String> {
        var keys = Set<String>()
        for plugin in plugins {
            let relations = OriginalFilterRelationParser.relationsBestEffort(for: plugin)
            for relation in relations where isValidBundleIdentifier(relation.bundleIdentifier) {
                keys.insert(PluginApplicationControl.key(
                    pluginID: relation.pluginID,
                    bundleIdentifier: relation.bundleIdentifier
                ))
            }
        }
        return keys
    }

    public static func isValidBundleIdentifier(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == value,
              !trimmed.contains(where: { $0.isWhitespace }),
              trimmed.contains(".") else { return false }
        guard trimmed.count <= 255, !trimmed.hasPrefix("."), !trimmed.hasSuffix(".") else { return false }
        return trimmed.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy {
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-").contains($0)
            }
        }
    }
}

public enum PluginRelationControlError: Error, Equatable {
    case pluginNotFound
    case relationNotFound
    case invalidBundleIdentifier
}

/// Validates relation existence before allowing the APP-page switch to be changed.
/// It deliberately exposes no APP-wide switch and no third control level.
public actor PluginRelationControlService {
    private let plugins: PluginRepository
    private let controls: PluginApplicationControlRepository

    public init(plugins: PluginRepository, controls: PluginApplicationControlRepository) {
        self.plugins = plugins
        self.controls = controls
    }

    public func setEnabled(_ enabled: Bool, pluginID: UUID, bundleIdentifier: String) async throws {
        guard PluginRelationControlAuditor.isValidBundleIdentifier(bundleIdentifier) else {
            throw PluginRelationControlError.invalidBundleIdentifier
        }
        guard let plugin = try await plugins.all().first(where: { $0.id == pluginID }) else {
            throw PluginRelationControlError.pluginNotFound
        }
        let relations = OriginalFilterRelationParser.relationsBestEffort(for: plugin)
        guard relations.contains(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame }) else {
            throw PluginRelationControlError.relationNotFound
        }
        try await controls.setEnabled(enabled, pluginID: pluginID, bundleIdentifier: bundleIdentifier)
    }
}

/// Cross-repository lifecycle operations. Since JSON files are separate atomic writes,
/// deletion is ordered so a failed control cleanup can only leave harmless orphan rows;
/// the auditor/repair pass removes those rows on the next maintenance run.
public actor PluginRelationLifecycleService {
    private let plugins: PluginRepository
    private let applications: ApplicationRepository
    private let controls: PluginApplicationControlRepository

    public init(plugins: PluginRepository, applications: ApplicationRepository,
                controls: PluginApplicationControlRepository) {
        self.plugins = plugins
        self.applications = applications
        self.controls = controls
    }

    public func removePluginRecord(id: UUID) async throws {
        try await plugins.remove(id: id)
        try await controls.removeAll(for: id)
    }

    public func removeApplication(bundleIdentifier: String) async throws {
        try await applications.remove(bundleIdentifier: bundleIdentifier)
        try await controls.removeAll(forBundleIdentifier: bundleIdentifier)
    }

    public func replaceExtendedRelations(pluginID: UUID, with bundleIdentifiers: Set<String>) async throws {
        guard let existing = try await plugins.all().first(where: { $0.id == pluginID }) else {
            throw PluginRelationControlError.pluginNotFound
        }
        let cleaned = Set(bundleIdentifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard cleaned.allSatisfy(PluginRelationControlAuditor.isValidBundleIdentifier) else {
            throw PluginRelationControlError.invalidBundleIdentifier
        }
        var updated = existing
        updated.extendedBundleIdentifiers = cleaned
        try await plugins.upsert(updated)
        let stillValid = OriginalFilterRelationParser.relationsBestEffort(for: updated)
        let validBundleIDs = Set(stillValid.map { $0.bundleIdentifier.lowercased() })
        for removed in existing.extendedBundleIdentifiers where !validBundleIDs.contains(removed.lowercased()) {
            try await controls.remove(pluginID: pluginID, bundleIdentifier: removed)
        }
    }
}


/// Single decision entry point shared by the future runtime adapter and UI diagnostics.
/// It evaluates only the two user switches plus relation/application validity.
public actor PluginInjectionDecisionService {
    private let plugins: PluginRepository
    private let applications: ApplicationRepository
    private let controls: PluginApplicationControlRepository

    public init(plugins: PluginRepository, applications: ApplicationRepository,
                controls: PluginApplicationControlRepository) {
        self.plugins = plugins
        self.applications = applications
        self.controls = controls
    }

    public func shouldInject(pluginID: UUID, bundleIdentifier: String) async throws -> Bool {
        guard let plugin = try await plugins.all().first(where: { $0.id == pluginID }),
              let application = try await applications.all().first(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame })
        else { return false }

        let hasRelation = OriginalFilterRelationParser.relationsBestEffort(for: plugin)
            .contains { $0.bundleIdentifier.caseInsensitiveCompare(application.bundleIdentifier) == .orderedSame }
        guard hasRelation else { return false }

        let enabled = try await controls.isEnabled(
            pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier
        )
        let control = PluginApplicationControl(
            pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier, isEnabled: enabled
        )
        return PluginControlPolicy.mayInject(
            plugin: plugin, applicationBundleIdentifier: application.bundleIdentifier,
            relationControl: control, hasValidRelation: hasRelation
        )
    }
}
