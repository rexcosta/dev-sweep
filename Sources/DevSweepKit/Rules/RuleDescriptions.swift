import Foundation

extension Ecosystem {
    /// A name to show people, e.g. "Xcode & iOS".
    public var title: String {
        switch self {
        case .xcode: return "Xcode & iOS"
        case .android: return "Android & Gradle"
        case .kotlin: return "Kotlin Multiplatform"
        case .docker: return "Docker"
        case .rails: return "Ruby & Rails"
        case .postgres: return "Postgres"
        case .node: return "Node"
        case .ide: return "Android Studio & JetBrains"
        case .homebrew: return "Homebrew"
        case .custom: return "Your rules"
        }
    }
}

extension CleanupRule {
    /// Where the rule looks, in words: "~/Library/Developer/Xcode/DerivedData", or
    /// "build/ next to build.gradle.kts or build.gradle in your projects".
    public var whereDescription: String {
        if let rule = self as? any PathRule {
            return rule.paths.joined(separator: ", ")
        }
        if let rule = self as? any ProjectRule {
            return "\(rule.folder)/ next to \(rule.markers.joined(separator: " or ")) in your projects"
        }
        return "asks the tool that owns it"
    }
}

extension CleanStrategy {
    /// What cleaning does, in words: "empties it", "deletes *.log inside", …
    public var summary: String {
        switch self {
        case .delete: return "deletes it"
        case .deleteContents(let pattern):
            if let pattern { return "deletes \(pattern) inside" }
            return "empties it"
        case .truncate(let pattern): return "empties \(pattern) files in place"
        case .run(let command): return "runs `\(command.joined(separator: " "))`"
        case .reportOnly: return "report only"
        }
    }
}
