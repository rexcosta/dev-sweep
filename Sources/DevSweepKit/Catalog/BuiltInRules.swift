import Foundation

/// Every rule that ships with DevSweepKit. Use the per-ecosystem providers
/// (`XcodeRules()`, `DockerRules()`, …) if you only want some of them.
public struct BuiltInRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        var rules: [any CleanupRule] = []
        rules += XcodeRules().rules()
        rules += AndroidRules().rules()
        rules += KotlinRules().rules()
        rules += DockerRules().rules()
        rules += RailsRules().rules()
        rules += PostgresRules().rules()
        rules += NodeRules().rules()
        rules += IDERules().rules()
        rules += HomebrewRules().rules()
        return rules
    }
}
