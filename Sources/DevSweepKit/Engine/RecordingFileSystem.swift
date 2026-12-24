import Foundation

/// The disk of one scan. It passes everything on, and remembers the folders that couldn't be read,
/// because for those "nothing found" would be a wrong answer.
///
/// It never opens a folder that the scan didn't ask for, not even to find out why something is
/// missing: the consumer may have promised not to look there.
final class RecordingFileSystem: FileSystemReading, @unchecked Sendable {
    private let disk: any FileSystemReading
    /// The rules run at the same time.
    private let lock = NSLock()
    private var unread: [String: UnreadFolder] = [:]

    init(_ disk: any FileSystemReading) {
        self.disk = disk
    }

    /// By path, so that two scans of the same disk give the same list.
    var unreadFolders: [UnreadFolder] {
        lock.withLock { unread.values.sorted { $0.url.path < $1.url.path } }
    }

    var homeDirectory: URL { disk.homeDirectory }

    func kind(of url: URL) -> ItemKind? {
        let kind = disk.kind(of: url)
        if kind == nil, disk.isBehindLockedFolder(url) {
            record(url.deletingLastPathComponent(), .noPermission)
        }
        return kind
    }

    func isBehindLockedFolder(_ url: URL) -> Bool { disk.isBehindLockedFolder(url) }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        do {
            return try disk.contentsOfDirectory(at: url)
        } catch {
            // A path with * is also tried on files, and those have no contents.
            if disk.kind(of: url) == .directory { record(url, .noPermission) }
            throw error
        }
    }

    /// Lists a folder before it is measured, because the size of a locked one is 0 and no error.
    func usage(of url: URL) async throws -> DiskUsage {
        if disk.kind(of: url) == .directory { _ = try contentsOfDirectory(at: url) }
        return try await disk.usage(of: url)
    }

    /// Whether a project folder is a folder now. One that isn't is recorded, because the consumer named it.
    func isFolder(root: URL) -> Bool {
        switch disk.kind(of: root) {
        case .directory:
            return true
        case .symlink:
            record(root, .link)
        case .file, nil:
            record(root, disk.isBehindLockedFolder(root) ? .noPermission : .notFound)
        }
        return false
    }

    /// Records the link on the way to a fixed place, if there is one, because rules find nothing behind it.
    func recordLink(on pattern: String) {
        if let link = Glob.link(on: pattern, fileSystem: disk) { record(link, .link) }
    }

    private func record(_ url: URL, _ reason: UnreadFolder.Reason) {
        lock.withLock { unread[url.path] = UnreadFolder(url: url, reason: reason) }
    }
}
