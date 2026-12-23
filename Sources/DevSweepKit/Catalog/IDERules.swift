import Foundation

/// Android Studio and JetBrains IDEs (IntelliJ IDEA, Fleet, RubyMine…).
public struct IDERules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            FixedPathsRule(
                RuleInfo(
                    id: "ide-logs", title: "IDE logs", ecosystem: .ide, safety: .safe,
                    strategy: .delete
                ),
                paths: ["~/Library/Logs/Google/AndroidStudio*", "~/Library/Logs/JetBrains/*"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "ide-caches", title: "IDE caches and indexes", ecosystem: .ide, safety: .caution,
                    strategy: .delete,
                    note: "One folder per IDE version, so old versions are pure waste. Quit the IDE first.",
                    commandLineNote: "--older-than 30 keeps the one you use."
                ),
                paths: ["~/Library/Caches/Google/AndroidStudio*", "~/Library/Caches/JetBrains/*"]
            ),
        ]
    }
}
