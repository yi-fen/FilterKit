import Foundation

/// Exactly two user-controlled levels exist in FilterKit:
/// 1) Plugin.isGloballyEnabled: global switch on the Plugins page.
/// 2) PluginApplicationControl.isEnabled: one plugin for one APP, on the APP detail page.
/// Relation existence/validity is eligibility evidence, not an additional switch.
public enum PluginControlPolicy {
    public static func mayInject(
        plugin: Plugin,
        applicationBundleIdentifier: String,
        relationControl: PluginApplicationControl,
        hasValidRelation: Bool
    ) -> Bool {
        plugin.isReadyForInjection
            && plugin.isGloballyEnabled
            && relationControl.pluginID == plugin.id
            && relationControl.bundleIdentifier.caseInsensitiveCompare(applicationBundleIdentifier) == .orderedSame
            && relationControl.isEnabled
            && hasValidRelation
    }
}
