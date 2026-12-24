import Foundation

/// Runs commands with `Process`. It adds the usual Homebrew and Docker locations to PATH,
/// because a Mac app doesn't get your shell's PATH.
///
/// `CommandOutput.output` is standard output when the command succeeds, and standard error
/// (followed by any standard output) when it fails, so failures explain themselves.
public struct ProcessRunner: CommandRunning {
    public var extraPaths: [String]

    public init(extraPaths: [String] = ProcessRunner.defaultExtraPaths) {
        self.extraPaths = extraPaths
    }

    public static var defaultExtraPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin", "/usr/local/bin",
            home + "/.docker/bin", home + "/.orbstack/bin",
            "/Applications/Docker.app/Contents/Resources/bin",
        ]
    }

    public func run(_ command: [String], timeout: Duration) async throws -> CommandOutput {
        let extraPaths = self.extraPaths
        return try await Blocking.run {
            try ProcessRunner.runAndWait(command, timeout: timeout, extraPaths: extraPaths)
        }
    }

    static func runAndWait(_ command: [String], timeout: Duration, extraPaths: [String]) throws -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command

        var environment = ProcessInfo.processInfo.environment
        let currentPath = environment["PATH"].map { [$0] } ?? []
        environment["PATH"] = (currentPath + extraPaths).joined(separator: ":")
        process.environment = environment

        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // Drain both pipes while waiting, so a chatty command can't block on a full pipe.
        let output = PipeReader(standardOutput)
        let errors = PipeReader(standardError)

        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        if exited.wait(timeout: .now() + seconds) == .timedOut {
            process.terminate()
            throw SweepError.timedOut(command.joined(separator: " "))
        }

        let status = process.terminationStatus
        if status == 0 {
            return CommandOutput(status: status, output: output.text())
        }
        let combined = [errors.text(), output.text()].filter { !$0.isEmpty }.joined(separator: "\n")
        return CommandOutput(status: status, output: combined)
    }
}

/// Reads a pipe to the end on a background thread.
private final class PipeReader: @unchecked Sendable {
    private var data = Data()
    private let finished = DispatchSemaphore(value: 0)

    init(_ pipe: Pipe) {
        DispatchQueue.global(qos: .utility).async {
            self.data = pipe.fileHandleForReading.readDataToEndOfFile()
            self.finished.signal()
        }
    }

    /// Everything read, waiting up to five seconds for the pipe to close.
    func text() -> String {
        guard finished.wait(timeout: .now() + 5) == .success else { return "" }
        finished.signal()
        return String(decoding: data, as: UTF8.self)
    }
}
