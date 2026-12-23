import Foundation

/// The standard `Sweeper`. It walks your project folders once, runs every rule in parallel and
/// measures what the rules point at. When cleaning, it removes only what a rule would find again
/// right now, and every path goes through `SafetyGuard` first.
public struct SweepEngine: Sweeper {
    public var providers: [any RuleProvider]
    public var fileSystem: any FileSystemReading
    public var commands: any CommandRunning
    /// How many files or folders are measured at the same time.
    public var parallelism: Int

    public init(
        providers: [any RuleProvider] = [BuiltInRules()],
        fileSystem: any FileSystemReading = LocalFileSystem(),
        commands: any CommandRunning = ProcessRunner(),
        parallelism: Int = 8
    ) {
        self.providers = providers
        self.fileSystem = fileSystem
        self.commands = commands
        self.parallelism = max(1, parallelism)
    }

    // MARK: - Rules

    public func rules() throws -> [RuleInfo] {
        try loadRules().map { $0.info }
    }

    /// Every rule from every provider. Throws if two rules share an id.
    public func loadRules() throws -> [any CleanupRule] {
        var ids = Set<String>()
        var rules: [any CleanupRule] = []
        for provider in providers {
            for rule in try provider.rules() {
                guard ids.insert(rule.info.id).inserted else {
                    throw SweepError.duplicateRule(rule.info.id)
                }
                rules.append(rule)
            }
        }
        return rules
    }

    /// The usual code folders that exist: ~/Developer, ~/Projects, ~/AndroidStudioProjects…
    public func defaultProjectRoots() -> [URL] {
        Self.defaultRootNames
            .map { fileSystem.homeDirectory.appendingPathComponent($0) }
            .filter { fileSystem.kind(of: $0) == .directory }
    }

    static let defaultRootNames = [
        "Developer", "Projects", "Code", "dev", "src", "work", "workspace", "repos", "git",
        "AndroidStudioProjects", "IdeaProjects", "RubymineProjects", "StudioProjects",
    ]

    // MARK: - Scanning

    public func scan(_ options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let disk = RecordingFileSystem(fileSystem)
                    var engine = self
                    engine.fileSystem = disk
                    var report = try await engine.performScan(options, on: disk) { continuation.yield($0) }
                    report.unreadFolders = disk.unreadFolders
                    continuation.yield(.finished(report))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum RuleOutcome: Sendable {
        case found(RuleInfo, [Finding])
        case failed(ScanIssue)
    }

    /// `disk` is the `fileSystem` of this engine.
    private func performScan(
        _ options: ScanOptions,
        on disk: RecordingFileSystem,
        emit: @escaping @Sendable (ScanEvent) -> Void
    ) async throws -> ScanReport {
        let startedAt = Date()
        let rules = try loadRules().filter { rule in
            (options.ecosystems?.contains(rule.info.ecosystem) ?? true)
                && (options.ruleIDs?.contains(rule.info.id) ?? true)
        }
        let roots = (options.projectRoots ?? defaultProjectRoots()).map { $0.standardizedFileURL }
        let markers = Set(rules.compactMap { $0 as? any ProjectRule }.flatMap { $0.markers })
        let projects = try ProjectIndexer(
            fileSystem: fileSystem,
            roots: roots.filter { disk.isFolder(root: $0) },
            excluded: options.excludedFolders,
            maxDepth: options.maxDepth,
            markers: markers
        ).index()
        rules.compactMap { $0 as? any PathRule }.flatMap { $0.paths }.forEach { disk.recordLink(on: $0) }
        let context = ScanContext(fileSystem: fileSystem, commands: commands, projects: projects)
        let cutoff = options.olderThanDays.map { startedAt.addingTimeInterval(-Double($0) * 86_400) }
        let excluded = options.excludedFolders
        let limiter = Limiter(parallelism)
        emit(.started(ruleCount: rules.count, projectCount: projects.count))

        var findings: [Finding] = []
        var issues: [ScanIssue] = []
        try await withThrowingTaskGroup(of: RuleOutcome.self) { group in
            for rule in rules {
                group.addTask {
                    await self.scanRule(rule, context: context, cutoff: cutoff, excluded: excluded, limiter: limiter)
                }
            }
            for try await outcome in group {
                switch outcome {
                case .found(let info, let ruleFindings):
                    findings.append(contentsOf: ruleFindings)
                    emit(.ruleFinished(info, findings: ruleFindings))
                case .failed(let issue):
                    issues.append(issue)
                    emit(.ruleFailed(issue))
                }
            }
        }
        try Task.checkCancellation()

        return ScanReport(
            scannedAt: startedAt,
            options: options,
            projectRoots: roots,
            findings: findings.sorted { $0.usage.bytes > $1.usage.bytes },
            issues: issues.sorted { $0.rule.id < $1.rule.id }
        )
    }

    /// Locates and measures one rule. Never throws: a failure becomes an issue in the report.
    private func scanRule(
        _ rule: any CleanupRule,
        context: ScanContext,
        cutoff: Date?,
        excluded: [URL],
        limiter: Limiter
    ) async -> RuleOutcome {
        let info = rule.info
        do {
            switch try await rule.locate(in: context) {
            case .tool(let reclaimable):
                // Tool-owned storage has no ages, so it's left out of "older than" scans.
                guard cutoff == nil, let bytes = reclaimable, bytes > 0 else { return .found(info, []) }
                let usage = DiskUsage(bytes: bytes, lastModified: nil)
                return .found(info, [Finding(rule: info, location: nil, items: [], usage: usage)])

            case .places(let places):
                let wanted = Self.unique(places, excluding: excluded, fileSystem: fileSystem)
                let findings = try await withThrowingTaskGroup(of: (index: Int, finding: Finding?).self) { group in
                    for (index, place) in wanted.enumerated() {
                        group.addTask {
                            let finding = try await self.finding(
                                for: info, at: place, cutoff: cutoff, excluded: excluded, limiter: limiter
                            )
                            return (index, finding)
                        }
                    }
                    var results: [(index: Int, finding: Finding?)] = []
                    for try await result in group { results.append(result) }
                    return results.sorted { $0.index < $1.index }.compactMap { $0.finding }
                }
                return .found(info, findings)
            }
        } catch {
            return .failed(ScanIssue(rule: info, reason: error.localizedDescription))
        }
    }

    /// What one place holds, or nil if there's nothing to clean in it.
    private func finding(
        for info: RuleInfo,
        at place: URL,
        cutoff: Date?,
        excluded: [URL],
        limiter: Limiter
    ) async throws -> Finding? {
        let candidates = Self.candidates(for: info.strategy, at: place, fileSystem: fileSystem)
            .filter { !Self.touchesExcluded($0, excluded) }
        let items = try await measure(candidates, cutoff: cutoff, limiter: limiter)
        let bytes = items.reduce(Int64(0)) { $0 + $1.usage.bytes }
        guard bytes > 0 else { return nil }
        let newest = items.compactMap { $0.usage.lastModified }.max()
        return Finding(rule: info, location: place, items: items, usage: DiskUsage(bytes: bytes, lastModified: newest))
    }

    /// Measures items in parallel, at most `parallelism` at a time, keeping only those
    /// unchanged since `cutoff`. Items that vanish or can't be read are skipped.
    private func measure(_ urls: [URL], cutoff: Date?, limiter: Limiter) async throws -> [Finding.Item] {
        let fileSystem = self.fileSystem
        return try await withThrowingTaskGroup(of: Finding.Item?.self) { group in
            for url in urls {
                group.addTask {
                    await limiter.acquire()
                    let usage: DiskUsage
                    do {
                        usage = try await fileSystem.usage(of: url)
                        await limiter.release()
                    } catch is CancellationError {
                        await limiter.release()
                        throw CancellationError()
                    } catch {
                        await limiter.release()
                        return nil
                    }
                    if let cutoff {
                        guard let changed = usage.lastModified, changed < cutoff else { return nil }
                    }
                    return Finding.Item(url: url, usage: usage)
                }
            }
            var items: [Finding.Item] = []
            for try await item in group {
                if let item { items.append(item) }
            }
            return items.sorted { $0.usage.bytes > $1.usage.bytes }
        }
    }

    // MARK: - Cleaning

    public func clean(
        _ findings: [Finding],
        mode: CleanMode,
        within options: ScanOptions
    ) -> AsyncThrowingStream<CleanEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await performClean(findings, mode: mode, within: options) { continuation.yield($0) }
                    continuation.yield(.finished(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum Step: Sendable {
        case remove(URL, bytes: Int64)
        case truncate(URL, bytes: Int64)
        case run([String], bytes: Int64)

        var bytes: Int64 {
            switch self {
            case .remove(_, let bytes), .truncate(_, let bytes), .run(_, let bytes):
                return bytes
            }
        }

        var target: String {
            switch self {
            case .remove(let url, _), .truncate(let url, _):
                return url.path
            case .run(let command, _):
                return command.joined(separator: " ")
            }
        }
    }

    func performClean(
        _ findings: [Finding],
        mode: CleanMode,
        within options: ScanOptions,
        emit: @escaping @Sendable (CleanEvent) -> Void
    ) async throws -> CleanResult {
        let (steps, rejected) = try await plan(findings, within: options)
        emit(.started(steps: steps.count, bytes: steps.reduce(Int64(0)) { $0 + $1.bytes }))

        var result = CleanResult()
        for failure in rejected {
            result.failures.append(failure)
            emit(.stepFailed(target: failure.target, reason: failure.reason))
        }

        let remover: any ItemRemoving
        switch mode {
        case .delete: remover = PermanentRemover()
        case .trash: remover = TrashRemover()
        case .dryRun: remover = DryRunRemover()
        }
        let safetyGuard = SafetyGuard(homeDirectory: fileSystem.homeDirectory)

        for step in steps {
            try Task.checkCancellation()
            do {
                switch step {
                case .remove(let url, _):
                    try safetyGuard.check(url)
                    try await remover.remove(url)
                case .truncate(let url, _):
                    try safetyGuard.check(url)
                    try await remover.truncate(url)
                case .run(let command, _):
                    if mode != .dryRun {
                        let output = try await commands.run(command, timeout: .seconds(30 * 60))
                        guard output.status == 0 else {
                            throw SweepError.commandFailed(command.joined(separator: " "), output.output)
                        }
                    }
                }
                result.freedBytes += step.bytes
                result.cleanedSteps += 1
                emit(.stepFinished(target: step.target, freedBytes: step.bytes))
            } catch {
                let failure = CleanResult.Failure(target: step.target, reason: error.localizedDescription)
                result.failures.append(failure)
                emit(.stepFailed(target: failure.target, reason: failure.reason))
            }
        }
        return result
    }

    /// Turns the picked findings into steps, keeping only what their rule would find again now,
    /// and only where a scan with `options` may look. A finding that was saved, edited or made up
    /// can't make the engine remove anything else.
    private func plan(
        _ findings: [Finding],
        within options: ScanOptions
    ) async throws -> (steps: [Step], rejected: [CleanResult.Failure]) {
        var rulesByID: [String: any CleanupRule] = [:]
        for rule in try loadRules() {
            rulesByID[rule.info.id] = rule
        }

        // Rebuild only the project folders these findings came from, instead of walking the disk again.
        let context = ScanContext(
            fileSystem: fileSystem,
            commands: commands,
            projects: projectDirectories(for: findings, rulesByID: rulesByID)
        )

        // Paths are compared after links are followed, so a link in a project folder can't lead outside it.
        let projectRoots = (options.projectRoots ?? defaultProjectRoots()).map { $0.resolvingSymlinksInPath().path }
        let excluded = options.excludedFolders.map { $0.resolvingSymlinksInPath() }

        /// What isn't there anymore says so, whatever else is the reason to refuse it.
        func refused(_ url: URL, _ reason: String) -> CleanResult.Failure {
            .init(target: url.path, reason: fileSystem.kind(of: url) == nil ? "it isn't there anymore" : reason)
        }

        var steps: [Step] = []
        var rejected: [CleanResult.Failure] = []
        var placesByRule: [String: Set<String>] = [:]
        var plannedPaths = Set<String>()
        var plannedCommands = Set<[String]>()

        for finding in findings {
            let target = finding.location?.path ?? finding.rule.id
            guard let rule = rulesByID[finding.rule.id] else {
                rejected.append(.init(target: target, reason: "there's no rule called \(finding.rule.id)"))
                continue
            }
            guard options.ecosystems?.contains(rule.info.ecosystem) ?? true,
                  options.ruleIDs?.contains(rule.info.id) ?? true else {
                rejected.append(.init(target: target, reason: "\(rule.info.id) isn't one of the rules to clean with"))
                continue
            }
            switch rule.info.strategy {
            case .reportOnly:
                continue

            case .run(let command):
                guard plannedCommands.insert(command).inserted else { continue }
                // The tool is asked again, because it can have changed since the scan.
                do {
                    if case .tool(let bytes?) = try await rule.locate(in: context), bytes > 0 {
                        steps.append(.run(command, bytes: finding.usage.bytes))
                    } else {
                        rejected.append(.init(target: target, reason: "there's nothing left to clean"))
                    }
                } catch {
                    rejected.append(.init(target: target, reason: error.localizedDescription))
                }

            case .delete, .deleteContents, .truncate:
                guard let location = finding.location else {
                    rejected.append(.init(target: target, reason: "the finding has no location"))
                    continue
                }
                if placesByRule[rule.info.id] == nil {
                    placesByRule[rule.info.id] = try await currentPlaces(of: rule, in: context)
                }
                guard placesByRule[rule.info.id]?.contains(location.standardizedFileURL.path) == true else {
                    rejected.append(refused(location, "\(rule.info.id) doesn't find this place anymore"))
                    continue
                }
                if let rule = rule as? any ProjectRule {
                    let project = Self.project(of: location, by: rule).resolvingSymlinksInPath().path
                    guard projectRoots.contains(where: { Self.isInside(project, $0) }) else {
                        rejected.append(refused(location, "it isn't in one of the project folders"))
                        continue
                    }
                }
                let allowed = Set(
                    Self.candidates(for: rule.info.strategy, at: location, fileSystem: fileSystem)
                        .map { $0.standardizedFileURL.path }
                )
                for item in finding.items {
                    let path = item.url.standardizedFileURL.path
                    guard allowed.contains(path) else {
                        rejected.append(refused(item.url, "\(rule.info.id) doesn't clean this"))
                        continue
                    }
                    guard !Self.touchesExcluded(item.url.resolvingSymlinksInPath(), excluded) else {
                        rejected.append(refused(item.url, "it's in an excluded folder, or holds one"))
                        continue
                    }
                    guard plannedPaths.insert(path).inserted else { continue }
                    if case .truncate = rule.info.strategy {
                        steps.append(.truncate(item.url, bytes: item.usage.bytes))
                    } else {
                        steps.append(.remove(item.url, bytes: item.usage.bytes))
                    }
                }
            }
        }
        return (steps, rejected)
    }

    /// Where the rule finds things right now, as standardized paths.
    private func currentPlaces(of rule: any CleanupRule, in context: ScanContext) async throws -> Set<String> {
        guard case .places(let places) = try await rule.locate(in: context) else { return [] }
        var paths = Set<String>()
        for place in places {
            let kind = fileSystem.kind(of: place)
            if kind == .directory || kind == .file {
                paths.insert(place.standardizedFileURL.path)
            }
        }
        return paths
    }

    /// The project folders that project-rule findings point into, with the markers really there.
    private func projectDirectories(
        for findings: [Finding],
        rulesByID: [String: any CleanupRule]
    ) -> [ProjectDirectory] {
        var directories: [String: ProjectDirectory] = [:]
        for finding in findings {
            guard let location = finding.location,
                  let rule = rulesByID[finding.rule.id] as? any ProjectRule else { continue }
            let project = Self.project(of: location, by: rule)
            let expected = project.appendingPathComponent(rule.folder).standardizedFileURL.path
            guard expected == location.standardizedFileURL.path else { continue }
            let present = rule.markers.filter { fileSystem.kind(of: project.appendingPathComponent($0)) != nil }
            guard !present.isEmpty else { continue }
            var directory = directories[project.path] ?? ProjectDirectory(url: project, markers: [])
            directory.markers.formUnion(present)
            directories[project.path] = directory
        }
        return Array(directories.values)
    }

    /// The project that a place of the rule belongs to: the place without the parts of the rule's folder.
    private static func project(of location: URL, by rule: any ProjectRule) -> URL {
        var project = location.standardizedFileURL
        for _ in rule.folder.split(separator: "/") {
            project.deleteLastPathComponent()
        }
        return project
    }

    // MARK: - Shared helpers

    /// Whether `path` is the folder or inside it, and not only starts with the same letters.
    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Files never deleted when emptying a folder; they're usually committed to git.
    static let keepFiles: Set<String> = [".keep", ".gitkeep", ".gitignore"]

    /// The exact files or folders a strategy would remove or empty at `place`.
    static func candidates(for strategy: CleanStrategy, at place: URL, fileSystem: any FileSystemReading) -> [URL] {
        switch strategy {
        case .delete, .reportOnly, .run:
            return [place]
        case .deleteContents(let pattern):
            return children(of: place, fileSystem: fileSystem).filter { child in
                let name = child.lastPathComponent
                if keepFiles.contains(name) { return false }
                guard let pattern else { return true }
                return Glob.nameMatches(name, pattern)
            }
        case .truncate(let pattern):
            if fileSystem.kind(of: place) == .file {
                return Glob.nameMatches(place.lastPathComponent, pattern) ? [place] : []
            }
            return children(of: place, fileSystem: fileSystem).filter { child in
                Glob.nameMatches(child.lastPathComponent, pattern) && fileSystem.kind(of: child) == .file
            }
        }
    }

    /// A folder's entries, without symlinks. Empty if it isn't a folder.
    static func children(of url: URL, fileSystem: any FileSystemReading) -> [URL] {
        guard fileSystem.kind(of: url) == .directory else { return [] }
        let entries = (try? fileSystem.contentsOfDirectory(at: url)) ?? []
        return entries.filter { fileSystem.kind(of: $0) != .symlink }
    }

    /// Places without duplicates, symlinks, missing paths or excluded folders.
    static func unique(_ places: [URL], excluding excluded: [URL], fileSystem: any FileSystemReading) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for place in places {
            let path = place.standardizedFileURL.path
            let kind = fileSystem.kind(of: place)
            guard kind != nil, kind != .symlink, !isExcluded(path, excluded), seen.insert(path).inserted else {
                continue
            }
            result.append(place)
        }
        return result
    }

    /// Whether `path` is an excluded folder or inside one. Ignores letter case, like most Macs do.
    static func isExcluded(_ path: String, _ excluded: [URL]) -> Bool {
        let path = path.lowercased()
        return excluded.contains { folder in
            let excludedPath = folder.standardizedFileURL.path.lowercased()
            return path == excludedPath || path.hasPrefix(excludedPath + "/")
        }
    }

    /// Whether cleaning `url` would take something excluded with it: it's excluded, or holds an excluded folder.
    static func touchesExcluded(_ url: URL, _ excluded: [URL]) -> Bool {
        isExcluded(url.standardizedFileURL.path, excluded)
            || excluded.contains { isExcluded($0.standardizedFileURL.path, [url]) }
    }
}
