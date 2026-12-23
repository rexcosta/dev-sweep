import Foundation

/// node_modules, npm and Yarn caches, and Node versions.
public struct NodeRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            ProjectFolderRule(
                RuleInfo(
                    id: "node-modules", title: "node_modules folders", ecosystem: .node, safety: .caution,
                    strategy: .delete,
                    note: "Restore with npm, yarn or pnpm install.",
                    commandLineNote: "--older-than 30 skips anything installed in the last month."
                ),
                folder: "node_modules", markers: ["package.json"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "npm-cache", title: "npm cache", ecosystem: .node, safety: .caution,
                    strategy: .delete,
                    note: "Same as `npm cache clean --force`."
                ),
                paths: ["~/.npm/_cacache"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "yarn-cache", title: "Yarn cache", ecosystem: .node, safety: .caution,
                    strategy: .deleteContents()
                ),
                paths: ["~/Library/Caches/Yarn"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "node-versions", title: "Installed Node versions", ecosystem: .node, safety: .review,
                    strategy: .reportOnly,
                    note: "Remove old ones with your version manager, e.g. `nvm uninstall 18`."
                ),
                paths: [
                    "~/.nvm/versions/node/*", "~/.local/share/mise/installs/node/*",
                    "~/.asdf/installs/nodejs/*", "~/.volta/tools/image/node/*",
                ]
            ),
        ]
    }
}
