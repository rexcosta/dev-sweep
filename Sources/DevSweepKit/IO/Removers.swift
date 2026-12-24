import Foundation

/// Deletes for good. Frees the space right away.
public struct PermanentRemover: ItemRemoving {
    public init() {}

    public func remove(_ url: URL) async throws {
        try await Blocking.run {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                // A folder goes piece by piece, so what came before the error is gone.
                guard LocalFileSystem().kind(of: url) == .directory else { throw error }
                throw SweepError.partlyRemoved(error.localizedDescription)
            }
        }
    }

    public func truncate(_ url: URL) async throws {
        try await Blocking.run { try Truncation.truncate(url) }
    }
}

/// Moves to the Trash, so you can still get things back. The logs of a server are still emptied in place,
/// because a running one keeps writing to the file it has open.
public struct TrashRemover: ItemRemoving {
    public init() {}

    public func remove(_ url: URL) async throws {
        #if os(macOS)
        try await Blocking.run { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        #else
        throw SweepError.unsupported("Moving to the Trash only works on macOS")
        #endif
    }

    public func truncate(_ url: URL) async throws {
        try await Blocking.run { try Truncation.truncate(url) }
    }
}

/// Changes nothing and remembers what it would have done.
public actor DryRunRemover: ItemRemoving {
    public private(set) var removed: [URL] = []
    public private(set) var truncated: [URL] = []

    public init() {}

    public func remove(_ url: URL) async throws {
        removed.append(url)
    }

    public func truncate(_ url: URL) async throws {
        truncated.append(url)
    }
}

enum Truncation {
    /// Empties a file in place. A process that has it open keeps writing to the same file.
    static func truncate(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
    }
}
