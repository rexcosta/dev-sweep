import Foundation

/// Rails apps, Bundler and Ruby versions.
public struct RailsRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            ProjectFolderRule(
                RuleInfo(
                    id: "rails-logs", title: "Rails logs", ecosystem: .rails, safety: .safe,
                    strategy: .truncate(matching: "*.log"),
                    note: "Emptied in place, like `bin/rails log:clear`, so running servers keep logging."
                ),
                folder: "log", markers: ["config/application.rb"]
            ),
            ProjectFolderRule(
                RuleInfo(
                    id: "rails-tmp-cache", title: "Rails tmp/cache", ecosystem: .rails, safety: .safe,
                    strategy: .deleteContents(),
                    note: "Bootsnap and asset caches, like `bin/rails tmp:cache:clear`."
                ),
                folder: "tmp/cache", markers: ["config/application.rb"]
            ),
            ProjectFolderRule(
                RuleInfo(
                    id: "bundler-vendor", title: "vendor/bundle folders", ecosystem: .rails, safety: .caution,
                    strategy: .delete,
                    note: "Gems installed inside a project. Restore with `bundle install`."
                ),
                folder: "vendor/bundle", markers: ["Gemfile"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "ruby-versions", title: "Installed Ruby versions", ecosystem: .rails, safety: .review,
                    strategy: .reportOnly,
                    note: "Each version carries its own gems. Remove old ones with your version manager, e.g. `rbenv uninstall 3.1.4`."
                ),
                paths: [
                    "~/.rbenv/versions/*", "~/.rubies/*", "~/.rvm/rubies/*",
                    "~/.asdf/installs/ruby/*", "~/.local/share/mise/installs/ruby/*",
                ]
            ),
        ]
    }
}
