#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

/// Shared application identity presentation used by the Applications list and
/// Plugins association views. Association labels are optional and never infer install state.
public struct SharedApplicationRow: View {
    public let bundleIdentifier: String
    public let displayName: String
    public var badges: [String]
    public var trailingSystemImage: String?

    public init(bundleIdentifier: String, displayName: String, badges: [String] = [], trailingSystemImage: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.badges = badges
        self.trailingSystemImage = trailingSystemImage
    }

    public var body: some View {
        HStack(spacing: 10) {
            ApplicationIconView(bundleIdentifier: bundleIdentifier)
                .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName).font(.body).foregroundStyle(.primary).lineLimit(1)
                Text(bundleIdentifier).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !badges.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(badges, id: \.self) { badge in
                            Text(badge).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color(uiColor: .tertiarySystemFill)).clipShape(Capsule())
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            if let trailingSystemImage {
                Image(systemName: trailingSystemImage).foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }
}
#endif
