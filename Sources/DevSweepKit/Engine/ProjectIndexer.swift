import Foundation

/// Walks the project roots once and returns every folder that holds at least one marker file,
/// so each `ProjectRule` only has to filter the list.
struct ProjectIndexer {
    var fileSystem: any FileSystemReading
    var roots: [URL]
    var excluded: [URL]
    var maxDepth: Int
    var markers: Set<String>

    /// Build output, dependencies and bundles: never worth walking into. Hidden folders are skipped too.
    static let skippedNames: Set<String> = [
        "node_modules", "Pods", "Carthage", "build", "DerivedData", "vendor", "tmp", "log", "logs",
        "target", "dist", "out", "coverage", "venv", "__pycache__",
    ]
    static let skippedExtensions: Set<String> = [
        "app", "framework", "xcframework", "xcodeproj", "xcworkspace", "xcassets", "bundle", "lproj",
    ]
    /// Folders macOS guards with a permission prompt. Only skipped when a root is the home folder.
    static let privateHomeFolders: Set<String> = [
        "Library", "Documents", "Desktop", "Downloads", "Pictures", "Music", "Movies", "Applications", "Public",
    ]

    func index() throws -> [ProjectDirectory] {
        guard !markers.isEmpty else { return [] }
        let plainMarkers = markers.filter { !$0.contains("/") }
        let nestedMarkers = markers.filter { $0.contains("/") }
        let homePath = fileSystem.homeDirectory.standardizedFileURL.path

        var found: [ProjectDirectory] = []
        var visited = Set<String>()
        var stack: [(url: URL, depth: Int)] = roots.map { (url: $0, depth: 0) }

        while let next = stack.popLast() {
            try Task.checkCancellation()
            let path = next.url.standardizedFileURL.path
            guard visited.insert(path).inserted,
                  !SweepEngine.isExcluded(path, excluded),
                  fileSystem.kind(of: next.url) == .directory,
                  let children = try? fileSystem.contentsOfDirectory(at: next.url) else { continue }

            var present = Set(children.map { $0.lastPathComponent }).intersection(plainMarkers)
            for marker in nestedMarkers where fileSystem.kind(of: next.url.appendingPathComponent(marker)) != nil {
                present.insert(marker)
            }
            if !present.isEmpty {
                found.append(ProjectDirectory(url: next.url, markers: present))
            }

            guard next.depth < maxDepth else { continue }
            for child in children.reversed() {
                let name = child.lastPathComponent
                if Self.skip(name) || (path == homePath && Self.privateHomeFolders.contains(name)) { continue }
                if fileSystem.kind(of: child) == .directory {
                    stack.append((url: child, depth: next.depth + 1))
                }
            }
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    static func skip(_ name: String) -> Bool {
        if name.hasPrefix(".") || skippedNames.contains(name) { return true }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return skippedExtensions.contains(String(name[name.index(after: dot)...]))
    }
}
