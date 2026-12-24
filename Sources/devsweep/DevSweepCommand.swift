import ArgumentParser
import DevSweepKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@main
struct DevSweepCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devsweep",
        abstract: "See and clean the disk space your dev tools leave behind.",
        discussion: """
        Start with `devsweep scan`, then clean what you want:
          devsweep clean                                     everything marked safe
          devsweep clean --level caution                     …plus what costs a download or a slow build
          devsweep clean xcode-derived-data --older-than 14  one rule, keeping recent work
        """,
        subcommands: [Scan.self, Clean.self, ListRules.self],
        defaultSubcommand: Scan.self
    )
}

struct Scan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what's taking space. Changes nothing.")

    @OptionGroup var ruleOptions: RuleOptions
    @OptionGroup var scope: ScopeOptions

    @Flag(help: "List every place, not just the three biggest per rule.")
    var details = false

    @Flag(help: "Print the report as JSON.")
    var json = false

    func run() async throws {
        let setup = try Setup(rules: ruleOptions, scope: scope)
        let report = try await Output.scan(setup.engine, setup.options, showProgress: !json)
        if json {
            let text = try Output.json(report)
            print(text)
        } else {
            Output.printReport(report, details: details)
        }
        Output.warnAboutMissingExclusions(of: setup.options)
    }
}

struct Clean: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Delete what a scan finds. Shows the list and asks first.",
        discussion: """
        With no rule ids, cleans every rule up to --level. Review rules only run when you name \
        them, and report-only rules are never cleaned.
        """
    )

    @Argument(help: ArgumentHelp("Rule ids to clean. `devsweep rules` lists them.", valueName: "rule"))
    var ruleIDs: [String] = []

    @OptionGroup var ruleOptions: RuleOptions
    @OptionGroup var scope: ScopeOptions

    @Option(help: "safe, or caution to include what costs a download or a slow build. Ignored when you name rules.")
    var level: String = "safe"

    @Flag(help: "Move to the Trash instead of deleting. Logs that are emptied in place, Docker and simulators for removed iOS versions are still cleaned for good.")
    var trash = false

    @Flag(help: "Show what would be cleaned and change nothing.")
    var dryRun = false

    @Flag(name: .shortAndLong, help: "Don't ask for confirmation.")
    var yes = false

    func validate() throws {
        guard level == "safe" || level == "caution" else {
            throw ValidationError("--level must be safe or caution. Review rules only run when you name them.")
        }
        guard !(trash && dryRun) else {
            throw ValidationError("Use --trash or --dry-run, not both.")
        }
    }

    func run() async throws {
        let setup = try Setup(rules: ruleOptions, scope: scope)
        var options = setup.options
        let maxSafety: Safety

        if ruleIDs.isEmpty {
            maxSafety = level == "caution" ? .caution : .safe
        } else {
            let known = try setup.engine.rules()
            for id in ruleIDs where !known.contains(where: { $0.id == id }) {
                throw ValidationError("Unknown rule '\(id)'. Run `devsweep rules` to see them all.")
            }
            for rule in known where ruleIDs.contains(rule.id) && rule.strategy == .reportOnly {
                Output.note("\(rule.id) is report-only, so it's never cleaned. \(Output.note(of: rule))")
            }
            options.ruleIDs = Set(ruleIDs)
            maxSafety = .review
        }

        let report = try await Output.scan(setup.engine, options, showProgress: true)
        let picked = Self.pick(from: report.findings, upTo: maxSafety)
        guard !picked.isEmpty else {
            print("Nothing to clean.")
            Output.printUnread(report.unreadFolders)
            Output.warnAboutMissingExclusions(of: options)
            return
        }
        Output.printPlan(picked, trash: trash, dryRun: dryRun)
        Output.printUnread(report.unreadFolders)
        Output.warnAboutMissingExclusions(of: options)
        print()

        if !dryRun && !yes {
            guard isatty(STDIN_FILENO) != 0 else {
                throw ValidationError("Not running in a terminal, so I can't ask. Pass --yes to confirm.")
            }
            print("Proceed? [y/N] ", terminator: "")
            fflush(stdout)
            let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            guard answer == "y" || answer == "yes" else {
                print("Nothing was changed.")
                return
            }
        }

        let mode: CleanMode = dryRun ? .dryRun : (trash ? .trash : .delete)
        var result = CleanResult()
        for try await event in setup.engine.clean(picked, mode: mode, within: options) {
            switch event {
            case .started:
                break
            case .stepFinished(let target, let bytes):
                Output.step(target, bytes: bytes, dryRun: dryRun)
            case .stepFailed(let target, let reason):
                Output.failure(target, reason: reason)
            case .finished(let finished):
                result = finished
            }
        }
        Output.printSummary(result, mode: mode)
        if !result.failures.isEmpty {
            throw ExitCode.failure
        }
    }

    /// What `clean` takes from a report: nothing above this level, and nothing that is report-only.
    static func pick(from findings: [Finding], upTo level: Safety) -> [Finding] {
        findings.filter { $0.rule.strategy != .reportOnly && $0.rule.safety <= level }
    }
}

struct ListRules: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rules",
        abstract: "List every place devsweep checks and what cleaning does there."
    )

    @OptionGroup var ruleOptions: RuleOptions

    func run() async throws {
        let setup = try Setup(rules: ruleOptions)
        let rules = try setup.engine.loadRules().filter { rule in
            (setup.options.ecosystems?.contains(rule.info.ecosystem) ?? true)
                && (setup.options.ruleIDs?.contains(rule.info.id) ?? true)
        }
        Output.printRules(rules)
    }
}
