#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Path patterns like `~/Library/Caches/JetBrains/*` or `~/Library/Developer/Xcode/* DeviceSupport`.
enum Glob {
    /// Every existing path matching `pattern`. `~` is the home folder, and `*`, `?` and `[…]` work
    /// in any component. A match that is a symlink, or is behind one, is dropped.
    static func expand(_ pattern: String, fileSystem: any FileSystemReading) -> [URL] {
        let home = fileSystem.homeDirectory
        let full = expandTilde(pattern, home: home)
        guard full.hasPrefix("/") else { return [] }

        var found = [URL(fileURLWithPath: "/")]
        let components = full.split(separator: "/").map { String($0) }
        for component in components {
            var next: [URL] = []
            for base in found {
                if isPattern(component) {
                    let children = (try? fileSystem.contentsOfDirectory(at: base)) ?? []
                    next.append(contentsOf: children.filter { nameMatches($0.lastPathComponent, component) })
                } else {
                    let candidate = base.appendingPathComponent(component)
                    if fileSystem.kind(of: candidate) != nil {
                        next.append(candidate)
                    }
                }
            }
            found = next
        }
        let trusted = trustedFolder(of: full, home: home)
        return found.filter {
            $0.path != "/" && fileSystem.kind(of: $0) != .symlink && !fileSystem.isBehindSymlink($0, below: trusted)
        }
    }

    /// The link that keeps `expand` from finding anything: the place of `pattern`, or a folder on the way to it.
    /// A link that only `*`, `?` or `[…]` matches doesn't count, because the rest of its folder is found.
    static func link(on pattern: String, fileSystem: any FileSystemReading) -> URL? {
        let full = expandTilde(pattern, home: fileSystem.homeDirectory)
        guard full.hasPrefix("/") else { return nil }

        var place = trustedFolder(of: full, home: fileSystem.homeDirectory)
        for component in full.split(separator: "/").dropFirst(place.pathComponents.count - 1).map({ String($0) }) {
            if isPattern(component) { return nil }
            place.appendPathComponent(component)
            if fileSystem.kind(of: place) == .symlink { return place }
        }
        return nil
    }

    /// The home folder or the top of the disk, where macOS itself links /tmp and /var. Links up to here are followed.
    private static func trustedFolder(of path: String, home: URL) -> URL {
        path.hasPrefix(home.path + "/") ? home : URL(fileURLWithPath: "/" + (path.split(separator: "/").first ?? ""))
    }

    /// Shell-style match of one file name, e.g. `nameMatches("debug.log", "*.log")`.
    static func nameMatches(_ name: String, _ pattern: String) -> Bool {
        fnmatch(pattern, name, 0) == 0
    }

    static func isPattern(_ component: String) -> Bool {
        component.contains("*") || component.contains("?") || component.contains("[")
    }

    static func expandTilde(_ path: String, home: URL) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.path + String(path.dropFirst(1)) }
        return path
    }
}
