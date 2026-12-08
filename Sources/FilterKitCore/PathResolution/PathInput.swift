import Foundation

enum PathInput {
    static func normalizedRelativePath(_ input: String) -> String? {
        guard !input.isEmpty, input.hasPrefix("/"), !input.contains("\\"), !input.contains("\0") else {
            return nil
        }
        let components = input.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("."), !components.contains("..") else { return nil }
        return "/" + components.joined(separator: "/")
    }

    static func append(root: String, relativePath: String) -> String? {
        guard let normalized = normalizedRelativePath(relativePath) else { return nil }
        let cleanRoot = root == "/" ? "" : root.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let result = cleanRoot.isEmpty ? normalized : "/" + cleanRoot + normalized
        return URL(fileURLWithPath: result).standardizedFileURL.path
    }
}
