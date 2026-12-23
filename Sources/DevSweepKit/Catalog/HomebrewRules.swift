import Foundation

/// Homebrew's download cache.
public struct HomebrewRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            FixedPathsRule(
                RuleInfo(
                    id: "homebrew-cache", title: "Homebrew downloads", ecosystem: .homebrew, safety: .safe,
                    strategy: .deleteContents(),
                    note: "Downloaded bottles. `brew cleanup --prune=all` also removes old versions of what you have installed."
                ),
                paths: ["~/Library/Caches/Homebrew"]
            ),
        ]
    }
}
