import Foundation

public enum SweepError: LocalizedError, Sendable, Equatable {
    case duplicateRule(String)
    case invalidRule(String)
    case refused(String)
    case commandFailed(String, String)
    case timedOut(String)
    case toolUnavailable(String)
    case unsupported(String)
    /// A folder that couldn't be deleted, and why.
    case partlyRemoved(String)

    public var errorDescription: String? {
        switch self {
        case .duplicateRule(let id):
            return "Two rules use the id \"\(id)\""
        case .invalidRule(let message), .toolUnavailable(let message), .unsupported(let message):
            return message
        case .refused(let reason):
            return "Refused: \(reason)"
        case .commandFailed(let command, let output):
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(command) failed" : "\(command) failed: \(detail)"
        case .timedOut(let command):
            return "\(command) took too long and was stopped"
        case .partlyRemoved(let reason):
            return "\(reason) Part of it may be gone."
        }
    }
}
