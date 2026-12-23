import Foundation

extension PathRule {
    /// Expands `paths` (`~` and `*` allowed) to the places that exist right now.
    public func locate(in context: ScanContext) async throws -> RuleMatch {
        .places(paths.flatMap { Glob.expand($0, fileSystem: context.fileSystem) })
    }
}

extension ProjectRule {
    /// Picks `folder` in every project folder that has one of `markers`.
    public func locate(in context: ScanContext) async throws -> RuleMatch {
        let places = context.projects
            .filter { !$0.markers.isDisjoint(with: markers) }
            .map { (project: $0.url, place: $0.url.appendingPathComponent(folder)) }
            .filter { context.fileSystem.kind(of: $0.place) == .directory }
            .filter { !context.fileSystem.isBehindSymlink($0.place, below: $0.project) }
        return .places(places.map { $0.place })
    }
}

extension FileSystemReading {
    /// Whether a folder on the way from `base` down to `url` is a symlink. A link could lead
    /// anywhere, so rules leave what's behind one alone.
    func isBehindSymlink(_ url: URL, below base: URL) -> Bool {
        var folder = base
        for name in url.pathComponents.dropFirst(base.pathComponents.count).dropLast() {
            folder.appendPathComponent(name)
            if kind(of: folder) == .symlink { return true }
        }
        return false
    }
}

/// A rule for fixed places, set up with values. Most built-in rules are one of these.
public struct FixedPathsRule: PathRule {
    public let info: RuleInfo
    public let paths: [String]

    public init(_ info: RuleInfo, paths: [String]) {
        self.info = info
        self.paths = paths
    }
}

/// A rule for a folder inside your projects, set up with values.
public struct ProjectFolderRule: ProjectRule {
    public let info: RuleInfo
    public let folder: String
    public let markers: [String]

    public init(_ info: RuleInfo, folder: String, markers: [String]) {
        self.info = info
        self.folder = folder
        self.markers = markers
    }
}
