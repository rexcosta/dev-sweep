import Foundation

/// The last line of defence, checked before every removal, whatever a rule says.
public struct SafetyGuard: Sendable {
    public var homeDirectory: URL

    public init(homeDirectory: URL) {
        self.homeDirectory = homeDirectory
    }

    /// Folders that are never removed themselves (their contents may be).
    static let systemFolders: Set<String> = [
        "/", "/Users", "/Library", "/System", "/Applications", "/Volumes", "/private", "/bin", "/sbin",
        "/etc", "/var", "/tmp", "/usr", "/usr/local", "/usr/local/var", "/opt", "/opt/homebrew", "/opt/homebrew/var",
    ]
    static let homeFolders = [
        "", "/Library", "/Library/Caches", "/Library/Developer", "/Library/Application Support", "/Library/Logs",
        "/Library/Containers", "/Documents", "/Desktop", "/Downloads",
        "/.config", "/.docker", "/.gradle", "/.android", "/.konan", "/.m2", "/.npm", "/.ssh",
    ] + SweepEngine.defaultRootNames.map { "/" + $0 }
    static let forbiddenComponents: Set<String> = [".git", ".ssh", ".gnupg"]

    /// Ignores letter case, because most Macs treat ~/library and ~/Library as the same folder.
    public func check(_ url: URL) throws {
        let standardized = url.standardizedFileURL
        let path = standardized.path.lowercased()
        let home = homeDirectory.standardizedFileURL.path

        if Self.systemFolders.contains(where: { $0.lowercased() == path })
            || Self.homeFolders.contains(where: { (home + $0).lowercased() == path }) {
            throw SweepError.refused("it's a protected folder")
        }
        let components = standardized.pathComponents.map { $0.lowercased() }
        if components.count < 4 {
            throw SweepError.refused("it's too close to the top of the disk")
        }
        if components.contains(where: { Self.forbiddenComponents.contains($0) }) {
            throw SweepError.refused("it's inside .git, .ssh or .gnupg")
        }
    }
}
