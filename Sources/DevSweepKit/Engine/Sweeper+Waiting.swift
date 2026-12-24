import Foundation

extension Sweeper {
    /// Scans and returns only the final report, for consumers that don't need progress.
    public func report(for options: ScanOptions = ScanOptions()) async throws -> ScanReport {
        for try await event in scan(options) {
            if case .finished(let report) = event { return report }
        }
        throw CancellationError()
    }

    /// Cleans and returns only the final result, for consumers that don't need progress.
    public func cleanResult(for findings: [Finding], mode: CleanMode, within options: ScanOptions) async throws -> CleanResult {
        for try await event in clean(findings, mode: mode, within: options) {
            if case .finished(let result) = event { return result }
        }
        throw CancellationError()
    }
}
