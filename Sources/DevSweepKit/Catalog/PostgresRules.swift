import Foundation

/// Postgres from Homebrew or Postgres.app. (Postgres in Docker shows up under Docker volumes.)
public struct PostgresRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            FixedPathsRule(
                RuleInfo(
                    id: "postgres-logs", title: "Postgres logs", ecosystem: .postgres, safety: .safe,
                    strategy: .truncate(matching: "postgres*.log"),
                    note: "Server logs from Homebrew or Postgres.app, emptied in place so the server keeps logging."
                ),
                paths: [
                    "/opt/homebrew/var/log", "/usr/local/var/log",
                    "/opt/homebrew/var/postgres*/log", "/usr/local/var/postgres*/log",
                    "~/Library/Application Support/Postgres/var-*",
                    "~/Library/Application Support/Postgres/var-*/log",
                ]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "postgres-data", title: "Postgres data folders", ecosystem: .postgres, safety: .review,
                    strategy: .reportOnly,
                    note: "Your databases. After a major upgrade the old version's folder stays behind: delete it yourself once you've migrated (`brew services list` shows which one runs). Per-database sizes: psql -c '\\l+'"
                ),
                paths: [
                    "/opt/homebrew/var/postgres*", "/usr/local/var/postgres*",
                    "~/Library/Application Support/Postgres/var-*",
                ]
            ),
        ]
    }
}
