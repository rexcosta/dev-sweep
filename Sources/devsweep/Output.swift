import DevSweepKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The reports, lists and notes that the tool prints.
enum Output {
    static let colors = isatty(STDOUT_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    static let progressEnabled = isatty(STDERR_FILENO) != 0

    // MARK: - Scanning

    /// Runs a scan, with a progress line on stderr when it's a terminal.
    static func scan(_ engine: SweepEngine, _ options: ScanOptions, showProgress: Bool) async throws -> ScanReport {
        let show = showProgress && progressEnabled
        var total = 0
        var done = 0
        if show { progress("Looking for projects…") }
        for try await event in engine.scan(options) {
            switch event {
            case .started(let ruleCount, let projectCount):
                total = ruleCount
                if show { progress("Found \(projectCount) project folders. Measuring…") }
            case .ruleFinished(let rule, _):
                done += 1
                if show { progress("Measuring \(done)/\(total): \(rule.title)") }
            case .ruleFailed(let issue):
                done += 1
                if show { progress("Measuring \(done)/\(total): \(issue.rule.title)") }
            case .finished(let report):
                if show { progress(nil) }
                return report
            }
        }
        throw CancellationError()
    }

    /// Rewrites the progress line on stderr. Nil clears it.
    static func progress(_ text: String?) {
        var line = "\r\u{1B}[2K"
        if let text {
            line += "\u{1B}[2m\(text.prefix(90))\u{1B}[0m"
        }
        FileHandle.standardError.write(Data(line.utf8))
    }

    // MARK: - Report

    static func printReport(_ report: ScanReport, details: Bool) {
        if report.projectRoots.isEmpty {
            print(dim("No project folders found. Point devsweep at your code with --root."))
        } else {
            let roots = report.projectRoots.map { CLIPaths.display($0) }.joined(separator: ", ")
            print(dim("Projects in \(roots)"))
        }

        guard !report.findings.isEmpty else {
            print("\nNothing to clean.")
            printIssues(report.issues)
            printUnread(report.unreadFolders)
            return
        }

        let byEcosystem = Dictionary(grouping: report.findings) { $0.rule.ecosystem }
        let ecosystems = byEcosystem.keys.sorted { total(byEcosystem[$0] ?? []) > total(byEcosystem[$1] ?? []) }
        for ecosystem in ecosystems {
            let findings = byEcosystem[ecosystem] ?? []
            print("\n" + bold("\(ecosystem.title.padded(to: 35))\(size(total(findings)).leftPadded(to: 10))"))
            for group in byRule(findings) {
                printRuleGroup(group, details: details)
            }
        }

        let cleanable = report.findings.filter { $0.rule.strategy != .reportOnly }
        let safeBytes = total(cleanable.filter { $0.rule.safety == .safe })
        let cautionBytes = total(cleanable.filter { $0.rule.safety == .caution })
        let reviewBytes = total(report.findings.filter { $0.rule.safety == .review || $0.rule.strategy == .reportOnly })
        let safeText = bold("Safe to clean: \(size(safeBytes))")
        print("\n\(safeText)   Caution: \(size(cautionBytes))   Review yourself: \(size(reviewBytes))")
        printIssues(report.issues)
        printUnread(report.unreadFolders)
        print(dim("""

        Clean with:
          devsweep clean                     everything marked safe
          devsweep clean --level caution     …plus what costs a download or a slow build
          devsweep clean <rule> --older-than 30
          devsweep clean --dry-run           see the list first
        """))
    }

    private static func printRuleGroup(_ group: [Finding], details: Bool) {
        let rule = group[0].rule
        let place: String
        if group.count == 1 {
            place = group[0].location.map { CLIPaths.display($0) } ?? rule.title
        } else {
            place = "\(group.count) places"
        }
        print("  \(rule.id.padded(to: 24))\(safety(rule.safety))\(size(total(group)).leftPadded(to: 10))  \(place)")

        if group.count > 1 {
            let shown = details ? group : Array(group.prefix(3))
            for finding in shown {
                let location = finding.location.map { CLIPaths.display($0) } ?? ""
                print(dim("      \(size(finding.usage.bytes).leftPadded(to: 10))  \(location)"))
            }
            if !details && group.count > 3 {
                print(dim("      … and \(group.count - 3) more (--details shows them all)"))
            }
        }
        let note = note(of: rule)
        if (rule.safety == .review || rule.strategy == .reportOnly) && !note.isEmpty {
            print(dim("      ↳ \(note)"))
        }
    }

    static func printIssues(_ issues: [ScanIssue]) {
        guard !issues.isEmpty else { return }
        print(dim("\nSkipped:"))
        for issue in issues {
            print(dim("  \(issue.rule.id): \(issue.reason)"))
        }
    }

    static func printUnread(_ folders: [UnreadFolder]) {
        guard !folders.isEmpty else { return }
        print("\n" + unread(folders))
    }

    /// Names the excluded folders that aren't there. It goes to stderr, because it's about the config file
    /// and not part of the report.
    static func warnAboutMissingExclusions(of options: ScanOptions) {
        guard let text = missingExclusions(of: options) else { return }
        fflush(stdout)
        FileHandle.standardError.write(Data("\n\(text)\n".utf8))
    }

    /// Nil when nothing is missing. A folder behind a locked one isn't named, because nobody can tell.
    static func missingExclusions(of options: ScanOptions) -> String? {
        let disk = LocalFileSystem()
        let missing = options.excludedFolders.filter { disk.kind(of: $0) == nil && !disk.isBehindLockedFolder($0) }
        guard !missing.isEmpty else { return nil }
        let lines = missing.map { "  \(CLIPaths.display($0))" }
        return (["These folders in `exclude` aren't there. Check the spelling, or connect their disk:"] + lines)
            .joined(separator: "\n")
    }

    static func unread(_ folders: [UnreadFolder]) -> String {
        let lines = folders.map { "  \(CLIPaths.display($0.url)): \(text(of: $0.reason))" }
        return (["Couldn't read:"] + lines).joined(separator: "\n")
    }

    private static func text(of reason: UnreadFolder.Reason) -> String {
        switch reason {
        case .noPermission: return "no permission"
        case .notFound: return "not found"
        case .link: return "a link, and a scan doesn't follow links"
        }
    }

    // MARK: - Cleaning

    static func printPlan(_ findings: [Finding], trash: Bool, dryRun: Bool) {
        print(plan(findings, trash: trash, dryRun: dryRun))
    }

    /// What `clean` is about to do, shown before it asks.
    static func plan(_ findings: [Finding], trash: Bool, dryRun: Bool) -> String {
        var lines = ["\n" + bold(dryRun ? "Would clean:" : "About to clean:")]
        var allToTrash = true
        for group in byRule(findings) {
            let rule = group[0].rule
            var what: String
            if case .run = rule.strategy {
                what = rule.strategy.summary
            } else {
                let count = group.reduce(0) { $0 + $1.items.count }
                let noun = count == 1 ? "item" : "items"
                what = "\(count) \(noun), \(rule.strategy.summary)"
            }
            if trash && !goesToTrash(rule.strategy) {
                what += ", for good"
                allToTrash = false
            }
            lines.append("  \(rule.id.padded(to: 24))\(safety(rule.safety))\(size(total(group)).leftPadded(to: 10))  \(what)")
            guard !dryRun else { continue }  // A dry run lists every path as it goes.
            for item in group.flatMap({ $0.items }).sorted(by: { $0.usage.bytes > $1.usage.bytes }) {
                lines.append(dim("      \(size(item.usage.bytes).leftPadded(to: 10))  \(CLIPaths.display(item.url))"))
            }
        }
        var totalLine = bold("  Total: \(size(total(findings)))")
        if trash {
            totalLine += allToTrash ? " (moved to the Trash)" : " (moved to the Trash, except what's marked \"for good\")"
        }
        lines.append(totalLine)
        return lines.joined(separator: "\n")
    }

    /// What is emptied in place, or cleaned by its own tool, doesn't end up in the Trash.
    private static func goesToTrash(_ strategy: CleanStrategy) -> Bool {
        switch strategy {
        case .delete, .deleteContents: return true
        case .truncate, .run, .reportOnly: return false
        }
    }

    static func step(_ target: String, bytes: Int64, dryRun: Bool) {
        let verb = dryRun ? "would clean" : "cleaned"
        print(dim("  \(verb) \(CLIPaths.display(target))  \(size(bytes))"))
    }

    static func failure(_ target: String, reason: String) {
        print("  \(red("✗")) \(CLIPaths.display(target)): \(reason)")
    }

    /// The note of a rule, and after it what only this command needs.
    static func note(of rule: RuleInfo) -> String {
        [rule.note, rule.commandLineNote ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func note(_ text: String) {
        print(dim(text))
    }

    static func printSummary(_ result: CleanResult, mode: CleanMode) {
        let amount = size(result.freedBytes)
        switch mode {
        case .dryRun:
            print("\nDry run: would free \(amount). Nothing was changed.")
        case .trash:
            print("\nCleaned \(amount). What went to the Trash takes up space until you empty it.")
        case .delete:
            print("\n" + bold("Freed \(amount)."))
        }
        if !result.failures.isEmpty {
            print("\(result.failures.count) couldn't be cleaned (listed above).")
        }
    }

    // MARK: - Rules

    static func printRules(_ rules: [any CleanupRule]) {
        for ecosystem in Ecosystem.allCases {
            let group = rules.filter { $0.info.ecosystem == ecosystem }
            guard !group.isEmpty else { continue }
            print("\n" + bold(ecosystem.title))
            for rule in group {
                let info = rule.info
                let text = note(of: info)
                let note = text.isEmpty ? "" : ". \(text)"
                print("  \(info.id.padded(to: 24))\(safety(info.safety))\(info.title)")
                print(dim("      \(rule.whereDescription)"))
                print(dim("      \(info.strategy.summary)\(note)"))
            }
        }
        print(dim("""

        safe: rebuilt cheaply · caution: costs a download or a slow rebuild · review: only cleaned when you name it
        Add your own folders in ~/.config/devsweep/config.json (see the README).
        """))
    }

    // MARK: - JSON

    static func json(_ report: ScanReport) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Helpers

    static func byRule(_ findings: [Finding]) -> [[Finding]] {
        Dictionary(grouping: findings) { $0.rule.id }
            .values
            .map { group in group.sorted { $0.usage.bytes > $1.usage.bytes } }
            .sorted { total($0) > total($1) }
    }

    static func total(_ findings: [Finding]) -> Int64 {
        findings.reduce(Int64(0)) { $0 + $1.usage.bytes }
    }

    /// 31_500_000_000 → "31.5 GB". Decimal units, like Finder.
    static func size(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(bytes) B" }
        return String(format: "%.1f", value) + " " + units[unit]
    }

    static func bold(_ text: String) -> String { style(text, "1") }
    static func dim(_ text: String) -> String { style(text, "2") }
    static func red(_ text: String) -> String { style(text, "31") }

    static func safety(_ level: Safety) -> String {
        let text = level.rawValue.padded(to: 9)
        switch level {
        case .safe: return style(text, "32")
        case .caution: return style(text, "33")
        case .review: return style(text, "31")
        }
    }

    static func style(_ text: String, _ code: String) -> String {
        colors ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }
}

extension String {
    func padded(to width: Int) -> String {
        count >= width ? self + " " : self + String(repeating: " ", count: width - count)
    }

    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
