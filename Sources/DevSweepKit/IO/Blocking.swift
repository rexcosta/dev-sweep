import Foundation

/// Runs blocking file-system and process work on its own queue, off Swift's cooperative
/// thread pool, so a long scan never starves the rest of an app.
enum Blocking {
    private static let queue = DispatchQueue(label: "DevSweepKit.blocking", qos: .utility, attributes: .concurrent)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}

/// A flag a blocking loop can poll to notice that its task was cancelled.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
