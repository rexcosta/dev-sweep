import Foundation

/// The real disk, through FileManager. Sizes are space actually used on disk, like Finder shows.
public struct LocalFileSystem: FileSystemReading {
    public let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public func kind(of url: URL) -> ItemKind? {
        // attributesOfItem doesn't follow a symlink at the end of the path.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType else { return nil }
        switch type {
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symlink
        default: return .file
        }
    }

    public func isBehindLockedFolder(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) != 0 else { return false }
        return errno == EACCES || errno == EPERM
    }

    public func contentsOfDirectory(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(atPath: url.path)
            .sorted()
            .map { url.appendingPathComponent($0) }
    }

    public func usage(of url: URL) async throws -> DiskUsage {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await Blocking.run { try LocalFileSystem.measure(url, cancelled: flag) }
        } onCancel: {
            flag.cancel()
        }
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
    ]

    static func measure(_ url: URL, cancelled: CancelFlag) throws -> DiskUsage {
        let keySet = Set(keys)
        let top = try url.resourceValues(forKeys: keySet)
        if top.isSymbolicLink == true {
            return DiskUsage(bytes: 0, lastModified: nil)
        }
        var bytes = allocatedSize(top)
        var newest = top.contentModificationDate

        if top.isDirectory == true,
           let walker = FileManager.default.enumerator(
               at: url,
               includingPropertiesForKeys: keys,
               options: [],
               errorHandler: { _, _ in true }
           ) {
            var visited = 0
            for case let child as URL in walker {
                visited += 1
                if visited % 4_096 == 0, cancelled.isCancelled {
                    throw CancellationError()
                }
                guard let values = try? child.resourceValues(forKeys: keySet) else { continue }
                bytes += allocatedSize(values)
                if let changed = values.contentModificationDate, changed > (newest ?? .distantPast) {
                    newest = changed
                }
            }
        }
        return DiskUsage(bytes: bytes, lastModified: newest)
    }

    private static func allocatedSize(_ values: URLResourceValues) -> Int64 {
        if values.isDirectory == true { return 0 }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }
}
