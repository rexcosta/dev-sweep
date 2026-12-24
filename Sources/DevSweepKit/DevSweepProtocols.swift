//
//  DevSweepProtocols.swift
//  DevSweepKit
//
//  The protocols of DevSweepKit, and the values that they pass on.
//  Needs a package with `platforms: [.macOS(.v13)]` (async/await and Duration).
//
//  A Mac app and a command-line tool use it the same way:
//
//    let sweeper: any Sweeper = …
//    for try await event in sweeper.scan(ScanOptions()) { … }       // progress and findings as they come
//    // the consumer decides what to clean from the report
//    for try await event in sweeper.clean(picked, mode: .trash, within: report.options) { … }
//
//  Rules only say where junk is. The engine measures it, and only the engine deletes,
//  and only things a rule would find again right now.
//

import Foundation

// MARK: - Rules: the folders to watch

/// One kind of disk junk (DerivedData, Gradle caches, Docker build cache, Rails logs…).
/// A rule only says where its junk is. It never measures or deletes anything itself.
///
/// Most rules adopt `PathRule` or `ProjectRule` and get `locate` from a default implementation.
/// Tool-owned storage (Docker, simulators for removed iOS versions) implements `locate` itself and returns `.tool`.
public protocol CleanupRule: Sendable {
    var info: RuleInfo { get }

    /// Where this rule's junk is right now. For files, keep it cheap: list folders but don't
    /// measure them. The engine measures everything in parallel.
    func locate(in context: ScanContext) async throws -> RuleMatch
}

/// Junk at fixed places. `~` and `*` work in any part of the path.
///
///     struct DerivedData: PathRule {
///         let info = RuleInfo(
///             id: "xcode-derived-data", title: "Xcode DerivedData",
///             ecosystem: .xcode, safety: .safe, strategy: .deleteContents(),
///             note: "Rebuilt by Xcode.",
///             commandLineNote: "--older-than 14 keeps the projects you're working on.")
///         let paths = ["~/Library/Developer/Xcode/DerivedData"]
///     }
public protocol PathRule: CleanupRule {
    var paths: [String] { get }
}

/// Junk inside your projects, recognised by a marker file next to it:
/// `build` next to `build.gradle.kts`, `node_modules` next to `package.json`,
/// `tmp/cache` next to `config/application.rb`.
public protocol ProjectRule: CleanupRule {
    /// Relative to the project folder, e.g. "build" or "tmp/cache".
    var folder: String { get }
    /// Any one of these (relative to the project folder) marks a project.
    var markers: [String] { get }
}

/// Where rules come from: the built-in ones (one provider per ecosystem), a JSON file for the
/// CLI, the app's own settings…
public protocol RuleProvider: Sendable {
    func rules() throws -> [any CleanupRule]
}

// MARK: - Side effects, behind protocols so each consumer and the tests can swap them

/// Read-only access to the disk. Never follows a symlink at the end of a path.
/// A sandboxed app could implement this on top of security-scoped bookmarks.
public protocol FileSystemReading: Sendable {
    var homeDirectory: URL { get }
    /// Nil if nothing is there, and also if a locked folder on the way hides what is.
    func kind(of url: URL) -> ItemKind?
    /// Whether a folder on the way to `url` is locked, so that nobody can tell if something is there.
    func isBehindLockedFolder(_ url: URL) -> Bool
    func contentsOfDirectory(at url: URL) throws -> [URL]
    /// Space used on disk, and the newest change anywhere inside. Can be slow on big folders.
    func usage(of url: URL) async throws -> DiskUsage
}

extension FileSystemReading {
    /// For a disk without locked folders, such as one made up for a test.
    public func isBehindLockedFolder(_ url: URL) -> Bool { false }
}

/// The only thing that removes anything: delete for good, move to the Trash, or a dry run that
/// only records. The engine calls it only after a guard that refuses `~`, `~/Library`,
/// the usual project roots (`~/Developer`, `~/Projects`…) and anything inside `.git`.
public protocol ItemRemoving: Sendable {
    func remove(_ url: URL) async throws
    /// Empties a file in place, for logs a running server keeps open.
    func truncate(_ url: URL) async throws
}

/// Runs the tools that own their storage (`docker`, `xcrun simctl`). In a Mac app the runner
/// has to add Homebrew and Docker to PATH itself, because apps don't get your shell's PATH.
public protocol CommandRunning: Sendable {
    func run(_ command: [String], timeout: Duration) async throws -> CommandOutput
}

// MARK: - The engine a Mac app or the CLI talks to

public protocol Sweeper: Sendable {
    /// Every rule it knows: the built-in ones plus the consumer's own.
    func rules() throws -> [RuleInfo]

    /// Scans and streams progress and findings as each rule finishes, ending with `.finished`.
    /// Read-only. A rule that fails (Docker not running, no permission) becomes an issue in the
    /// report instead of stopping the scan. Cancel the task that iterates the stream to stop.
    func scan(_ options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error>

    /// Cleans the findings the consumer picked: whole findings, or findings with only some of
    /// their items left in. Each item is first checked against what its rule finds right now,
    /// so a saved or edited report can't delete anything else. Report-only findings are skipped.
    ///
    /// `options` is the limit: only what a scan with these options may look at is cleaned. That is, what
    /// their rules find, in their project folders, and nothing in their excluded folders. Links are followed
    /// before paths are compared, so a link can't lead outside. Only the age and the depth aren't checked again.
    func clean(_ findings: [Finding], mode: CleanMode, within options: ScanOptions) -> AsyncThrowingStream<CleanEvent, any Error>
}

// MARK: - Values: plain data, Codable wherever a consumer may want to save or print it

public enum Ecosystem: String, Sendable, Hashable, Codable, CaseIterable {
    case xcode, android, kotlin, docker, rails, postgres, node, ide, homebrew, custom
}

/// How risky cleaning is. Information for the consumer to decide with, not a warning.
public enum Safety: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    /// Rebuilt automatically at little cost: build folders, DerivedData, logs.
    case safe
    /// Rebuilt automatically, but costs a big download or a slow build: Gradle caches, node_modules, Docker images.
    case caution
    /// May hold something you can't get back: archives with dSYMs, emulators, stopped Docker containers, Postgres data.
    case review

    public static func < (lhs: Safety, rhs: Safety) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// What cleaning does at a place a rule found.
public enum CleanStrategy: Sendable, Hashable, Codable {
    /// Delete the folder or file itself (node_modules, build).
    case delete
    /// Keep the folder and delete what's inside, optionally only names matching a glob like "*.log".
    case deleteContents(matching: String? = nil)
    /// Empty matching files in place (Rails and Postgres logs).
    case truncate(matching: String)
    /// Let the owning tool clean up, e.g. ["docker", "builder", "prune", "--all", "--force"].
    case run(command: [String])
    /// Only report the size; you clean it with the owning tool (Postgres data, emulators).
    case reportOnly
}

/// Everything about a rule except how it finds things.
public struct RuleInfo: Sendable, Hashable, Codable, Identifiable {
    /// What you type on the command line, e.g. "xcode-derived-data".
    public var id: String
    public var title: String
    public var ecosystem: Ecosystem
    public var safety: Safety
    public var strategy: CleanStrategy
    /// What it is, and what to know before cleaning it. An app shows it too, so it names no option of `devsweep`.
    public var note: String
    /// What only `devsweep` prints after the note, such as an option that helps with this rule.
    public var commandLineNote: String?

    public init(
        id: String,
        title: String,
        ecosystem: Ecosystem,
        safety: Safety,
        strategy: CleanStrategy,
        note: String = "",
        commandLineNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.ecosystem = ecosystem
        self.safety = safety
        self.strategy = strategy
        self.note = note
        self.commandLineNote = commandLineNote
    }
}

/// What `CleanupRule.locate` found.
public enum RuleMatch: Sendable {
    /// Files or folders. The engine works out what to clean in them from the rule's strategy.
    case places([URL])
    /// Storage a tool owns, and how much its clean command would free. Nil if the tool isn't
    /// installed. If it's installed but can't answer (Docker not running), throw instead: that
    /// becomes an issue in the report. Pairs with a `.run` or `.reportOnly` strategy.
    case tool(reclaimableBytes: Int64?)
}

public enum ItemKind: Sendable, Hashable {
    case file, directory, symlink
}

public struct DiskUsage: Sendable, Hashable, Codable {
    public var bytes: Int64
    public var lastModified: Date?

    public init(bytes: Int64, lastModified: Date?) {
        self.bytes = bytes
        self.lastModified = lastModified
    }
}

/// What one rule found in one place, and exactly what cleaning it would touch.
public struct Finding: Sendable, Hashable, Codable, Identifiable {
    public struct Item: Sendable, Hashable, Codable, Identifiable {
        public var url: URL
        public var usage: DiskUsage

        public var id: URL { url }

        public init(url: URL, usage: DiskUsage) {
            self.url = url
            self.usage = usage
        }
    }

    public var rule: RuleInfo
    /// Nil for tool-owned storage.
    public var location: URL?
    /// What cleaning would delete or empty. Empty for tool-owned storage.
    public var items: [Item]
    /// What cleaning would free, and the newest change. For report-only rules, the total size.
    public var usage: DiskUsage

    public var id: String { rule.id + ":" + (location?.path ?? "tool") }

    public init(rule: RuleInfo, location: URL?, items: [Item], usage: DiskUsage) {
        self.rule = rule
        self.location = location
        self.items = items
        self.usage = usage
    }
}

/// Why a rule produced nothing, e.g. "Docker isn't running" or a permission error.
public struct ScanIssue: Sendable, Hashable, Codable {
    public var rule: RuleInfo
    public var reason: String

    public init(rule: RuleInfo, reason: String) {
        self.rule = rule
        self.reason = reason
    }
}

/// A folder that a scan had to read and couldn't. What is in it isn't in the findings.
public struct UnreadFolder: Sendable, Hashable, Codable, Identifiable {
    public enum Reason: String, Sendable, Hashable, Codable {
        /// It's there, but may not be opened: its permissions, or the privacy settings of macOS.
        case noPermission
        /// It isn't there. Only for project folders: a fixed place that isn't there is normal.
        case notFound
        /// It's a link: a project folder, a fixed place, or a folder on the way to a fixed place. A scan doesn't
        /// follow links, because they can lead anywhere.
        case link
    }

    public var url: URL
    public var reason: Reason

    public var id: String { url.path }

    public init(url: URL, reason: Reason) {
        self.url = url
        self.reason = reason
    }
}

public struct ScanReport: Sendable, Hashable, Codable {
    public var scannedAt: Date
    public var options: ScanOptions
    /// The project folders actually scanned, after defaults were applied.
    public var projectRoots: [URL]
    public var findings: [Finding]
    public var issues: [ScanIssue]
    /// The folders that couldn't be read, by path. A locked folder deep inside something that was
    /// measured isn't here, so that size is too small. A link inside a project folder isn't here either.
    public var unreadFolders: [UnreadFolder]

    public init(
        scannedAt: Date,
        options: ScanOptions,
        projectRoots: [URL],
        findings: [Finding],
        issues: [ScanIssue],
        unreadFolders: [UnreadFolder] = []
    ) {
        self.scannedAt = scannedAt
        self.options = options
        self.projectRoots = projectRoots
        self.findings = findings
        self.issues = issues
        self.unreadFolders = unreadFolders
    }
}

public enum ScanEvent: Sendable {
    /// Your project folders have been walked and measuring starts.
    /// Until this arrives, the engine is still looking for projects.
    case started(ruleCount: Int, projectCount: Int)
    /// One rule is done. `findings` can be empty.
    case ruleFinished(RuleInfo, findings: [Finding])
    /// One rule couldn't run. The scan carries on.
    case ruleFailed(ScanIssue)
    case finished(ScanReport)
}

public enum CleanEvent: Sendable {
    /// What's about to happen: how many paths or commands, holding how many bytes.
    case started(steps: Int, bytes: Int64)
    /// One path removed or emptied, or one command run.
    case stepFinished(target: String, freedBytes: Int64)
    case stepFailed(target: String, reason: String)
    case finished(CleanResult)
}

public struct CleanResult: Sendable, Hashable, Codable {
    public struct Failure: Sendable, Hashable, Codable {
        public var target: String
        public var reason: String

        public init(target: String, reason: String) {
            self.target = target
            self.reason = reason
        }
    }

    public var freedBytes: Int64
    public var cleanedSteps: Int
    public var failures: [Failure]

    public init(freedBytes: Int64 = 0, cleanedSteps: Int = 0, failures: [Failure] = []) {
        self.freedBytes = freedBytes
        self.cleanedSteps = cleanedSteps
        self.failures = failures
    }
}

public enum CleanMode: Sendable, Hashable {
    /// Delete for good. Frees the space right away.
    case delete
    /// Move to the Trash. Frees nothing until it's emptied.
    case trash
    /// Change nothing. The events describe what would happen.
    case dryRun
}

public struct ScanOptions: Sendable, Hashable, Codable {
    /// Folders with your projects. Nil means ~/Developer, ~/Projects, … whichever exist.
    public var projectRoots: [URL]?
    /// Never look inside these.
    public var excludedFolders: [URL]
    /// How many folders deep to look for projects in each root.
    public var maxDepth: Int
    /// Nil means every ecosystem.
    public var ecosystems: Set<Ecosystem>?
    /// Nil means every rule.
    public var ruleIDs: Set<String>?
    /// Only things unchanged for at least this many days. Tool-owned storage is skipped when set.
    public var olderThanDays: Int?

    public init(
        projectRoots: [URL]? = nil,
        excludedFolders: [URL] = [],
        maxDepth: Int = 6,
        ecosystems: Set<Ecosystem>? = nil,
        ruleIDs: Set<String>? = nil,
        olderThanDays: Int? = nil
    ) {
        self.projectRoots = projectRoots
        self.excludedFolders = excludedFolders
        self.maxDepth = maxDepth
        self.ecosystems = ecosystems
        self.ruleIDs = ruleIDs
        self.olderThanDays = olderThanDays
    }
}

/// A folder in your project roots that holds at least one marker file. The engine finds these
/// in a single walk, so ProjectRules only filter this list instead of walking the disk again.
public struct ProjectDirectory: Sendable, Hashable {
    public var url: URL
    /// The markers present, e.g. ["build.gradle.kts", "settings.gradle.kts"].
    public var markers: Set<String>

    public init(url: URL, markers: Set<String>) {
        self.url = url
        self.markers = markers
    }
}

/// What a rule may use to locate its junk. There's no remover in here: rules can't delete.
public struct ScanContext: Sendable {
    public var fileSystem: any FileSystemReading
    public var commands: any CommandRunning
    public var projects: [ProjectDirectory]

    public init(fileSystem: any FileSystemReading, commands: any CommandRunning, projects: [ProjectDirectory]) {
        self.fileSystem = fileSystem
        self.commands = commands
        self.projects = projects
    }
}

public struct CommandOutput: Sendable, Hashable {
    public var status: Int32
    public var output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}
