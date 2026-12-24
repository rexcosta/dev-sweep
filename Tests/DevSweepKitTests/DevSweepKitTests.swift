import XCTest
@testable import DevSweepKit

/// Every test runs against a fake home folder in a temporary directory and fake commands,
/// so nothing on your machine is read or touched.
final class DevSweepKitTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appendingPathComponent("home") }
    private var projects: URL { home.appendingPathComponent("Developer") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("devsweep-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Scanning

    func testScanFindsGlobalAndProjectJunk() async throws {
        try makeFakeMachine()
        let report = try await scan(engine())

        let found = Set(report.findings.map { "\($0.rule.id) \(relative($0.location))" })
        XCTAssertEqual(found, [
            "xcode-derived-data Library/Developer/Xcode/DerivedData",
            "rails-logs Developer/shop/log",
            "rails-tmp-cache Developer/shop/tmp/cache",
            "node-modules Developer/shop/node_modules",
            "gradle-project-cache Developer/kmp/.gradle",
            "kotlin-project-cache Developer/kmp/.kotlin",
            "gradle-build Developer/kmp/shared/build",
            "pods Developer/kmp/iosApp/Pods",
            "swift-build Developer/tool/.build",
        ])
        XCTAssertTrue(report.issues.isEmpty, "\(report.issues)")
        XCTAssertEqual(report.projectRoots.map { $0.path }, [projects.standardizedFileURL.path])
    }

    func testDerivedDataIsSplitPerProjectBiggestFirst() async throws {
        try makeFakeMachine()
        let report = try await scan(engine(), ruleIDs: ["xcode-derived-data"])

        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(finding.items.map { $0.url.lastPathComponent }, ["AppB-def", "AppA-abc"])
        XCTAssertGreaterThanOrEqual(finding.usage.bytes, 130_000)
    }

    func testOlderThanKeepsRecentWork() async throws {
        try makeFakeMachine()
        try backdate(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppB-def"), days: 60)

        let report = try await scan(engine(), ruleIDs: ["xcode-derived-data"], olderThanDays: 30)

        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(report.findings.first?.items.map { $0.url.lastPathComponent }, ["AppB-def"])
    }

    func testGlobsWorkWithSpacesInNames() async throws {
        try file("Library/Developer/Xcode/iOS DeviceSupport/17.5 (21F79)/Symbols/a", size: 3_000)
        try file("Library/Developer/Xcode/watchOS DeviceSupport/10.5/Symbols/b", size: 3_000)

        let report = try await scan(engine(), ruleIDs: ["xcode-device-support"])

        let places = Set(report.findings.compactMap { $0.location?.lastPathComponent })
        XCTAssertEqual(places, ["iOS DeviceSupport", "watchOS DeviceSupport"])
    }

    /// Current Xcode versions keep simulator runtimes with macOS's own downloads, not in /Library/Developer.
    func testSimulatorRuntimesAreFoundWhereCurrentXcodeKeepsThem() async throws {
        let assets = "/System/Library/AssetsV2/com_apple_MobileAsset_"
        let runtimes = ["iOS", "watchOS"].map { URL(fileURLWithPath: "\(assets)\($0)SimulatorRuntime") }
        let disk = FakeDisk(folders: runtimes + [URL(fileURLWithPath: "\(assets)Font7")])
        let sweeper = SweepEngine(fileSystem: disk, commands: FakeCommands(responses: [:]))

        let report = try await sweeper.report(for: ScanOptions(projectRoots: [], ruleIDs: ["simulator-runtimes"]))

        XCTAssertEqual(Set(report.findings.compactMap { $0.location?.path }), Set(runtimes.map { $0.path }))
    }

    func testExcludedFoldersAreSkipped() async throws {
        try makeFakeMachine()
        let options = ScanOptions(
            projectRoots: [projects],
            excludedFolders: [projects.appendingPathComponent("shop")],
            ruleIDs: ["node-modules", "rails-logs"]
        )
        let report = try await engine().report(for: options)
        XCTAssertTrue(report.findings.isEmpty, "\(report.findings.map { relative($0.location) })")
    }

    func testExcludingIgnoresUpperAndLowerCase() async throws {
        try makeFakeMachine()
        let options = ScanOptions(
            projectRoots: [projects],
            excludedFolders: [home.appendingPathComponent("developer/SHOP")],
            ruleIDs: ["node-modules", "rails-logs"]
        )
        let report = try await engine().report(for: options)
        XCTAssertTrue(report.findings.isEmpty, "\(report.findings.map { relative($0.location) })")
    }

    func testExcludedFoldersInsideACleanedFolderAreLeftAlone() async throws {
        try makeFakeMachine()
        let options = ScanOptions(
            projectRoots: [projects],
            excludedFolders: [home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppB-def")],
            ruleIDs: ["xcode-derived-data"]
        )
        let report = try await engine().report(for: options)
        XCTAssertEqual(report.findings.flatMap { $0.items }.map { $0.url.lastPathComponent }, ["AppA-abc"])
    }

    func testFoldersHoldingAnExcludedFolderAreLeftAlone() async throws {
        try makeFakeMachine()
        let options = ScanOptions(
            projectRoots: [projects],
            excludedFolders: [projects.appendingPathComponent("kmp/shared/build/classes")],
            ruleIDs: ["gradle-build"]
        )
        let report = try await engine().report(for: options)
        XCTAssertTrue(report.findings.isEmpty, "\(report.findings.map { relative($0.location) })")
    }

    func testProjectFoldersBehindASymlinkAreNotFollowed() async throws {
        try file("elsewhere/tmp/cache/precious", size: 10_000, in: root)
        try file("Developer/blog/config/application.rb")
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("blog/tmp"),
            withDestinationURL: root.appendingPathComponent("elsewhere/tmp")
        )

        let report = try await scan(engine(), ruleIDs: ["rails-tmp-cache"])

        XCTAssertTrue(report.findings.isEmpty, "\(report.findings.map { relative($0.location) })")
    }

    func testFixedPlacesBehindASymlinkAreNotFollowed() async throws {
        try file("elsewhere/gradle/caches/modules-2/lib.jar", size: 10_000, in: root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".gradle"),
            withDestinationURL: root.appendingPathComponent("elsewhere/gradle")
        )

        let report = try await scan(engine(), ruleIDs: ["gradle-caches"])

        XCTAssertTrue(report.findings.isEmpty, "\(report.findings.map { relative($0.location) })")
    }

    func testPlacesOfOneRuleAreMeasuredInParallel() async throws {
        for name in ["a", "b", "c", "d", "e", "f"] {
            try file("Developer/\(name)/package.json")
            try file("Developer/\(name)/node_modules/left-pad/index.js", size: 5_000)
        }
        let disk = SlowDisk(disk: LocalFileSystem(homeDirectory: home))
        let sweeper = SweepEngine(fileSystem: disk, commands: FakeCommands(responses: [:]), parallelism: 3)

        let report = try await sweeper.report(for: ScanOptions(projectRoots: [projects], ruleIDs: ["node-modules"]))

        XCTAssertEqual(report.findings.count, 6)
        let mostAtOnce = await disk.gauge.most
        XCTAssertEqual(mostAtOnce, 3)
    }

    func testStreamReportsProgressAndEndsWithTheReport() async throws {
        try makeFakeMachine()
        var started = false
        var finishedRules = 0
        var report: ScanReport?
        let options = ScanOptions(projectRoots: [projects], ruleIDs: hermeticRuleIDs)
        for try await event in engine().scan(options) {
            switch event {
            case .started: started = true
            case .ruleFinished, .ruleFailed: finishedRules += 1
            case .finished(let finalReport): report = finalReport
            }
        }
        XCTAssertTrue(started)
        XCTAssertEqual(finishedRules, hermeticRuleIDs.count)
        XCTAssertNotNil(report)
    }

    // MARK: - Cleaning

    func testCleanEmptiesFoldersTruncatesLogsAndKeepsKeepFiles() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let report = try await scan(sweeper, ruleIDs: ["xcode-derived-data", "rails-logs", "node-modules"])

        let result = try await sweeper.cleanResult(for: report.findings, mode: .delete, within: report.options)

        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertGreaterThan(result.freedBytes, 0)
        let derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: derivedData.path), [])
        XCTAssertEqual(try Data(contentsOf: projects.appendingPathComponent("shop/log/development.log")).count, 0)
        XCTAssertTrue(exists(projects.appendingPathComponent("shop/log/.keep")))
        XCTAssertFalse(exists(projects.appendingPathComponent("shop/node_modules")))
        XCTAssertTrue(exists(root.appendingPathComponent("elsewhere/node_modules/precious.js")))
    }

    func testDryRunChangesNothing() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let before = try await scan(sweeper)

        let result = try await sweeper.cleanResult(for: before.findings, mode: .dryRun, within: before.options)

        XCTAssertGreaterThan(result.freedBytes, 0)
        let after = try await scan(sweeper)
        XCTAssertEqual(after.findings.map { $0.usage.bytes }.reduce(0, +), before.findings.map { $0.usage.bytes }.reduce(0, +))
    }

    func testCleanOnlyRemovesWhatTheRuleWouldFind() async throws {
        try makeFakeMachine()
        let thesis = try file("Documents/thesis.txt", size: 2_000)
        let sweeper = engine()
        let scanned = try await scan(sweeper, ruleIDs: ["xcode-derived-data"])
        var finding = try XCTUnwrap(scanned.findings.first)

        // An edited report: an extra item, and a copy pointing somewhere else entirely.
        finding.items.append(Finding.Item(url: thesis, usage: DiskUsage(bytes: 2_000, lastModified: nil)))
        var moved = finding
        moved.location = home.appendingPathComponent("Documents")

        let result = try await sweeper.cleanResult(for: [finding, moved], mode: .delete, within: scanned.options)

        XCTAssertTrue(exists(thesis))
        XCTAssertEqual(result.failures.count, 2, "\(result.failures)")
    }

    func testReportOnlyFindingsAreNeverCleaned() async throws {
        try file("Library/Developer/CoreSimulator/Devices/ABC/data/file", size: 5_000)
        let sweeper = engine()
        let report = try await scan(sweeper, ruleIDs: ["simulator-devices"])
        XCTAssertEqual(report.findings.count, 1)

        let result = try await sweeper.cleanResult(for: report.findings, mode: .delete, within: report.options)

        XCTAssertEqual(result.cleanedSteps, 0)
        XCTAssertTrue(exists(home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/ABC/data/file")))
    }

    func testGuardRefusesDangerousPaths() {
        let safetyGuard = SafetyGuard(homeDirectory: home)
        XCTAssertThrowsError(try safetyGuard.check(home))
        XCTAssertThrowsError(try safetyGuard.check(home.appendingPathComponent("Library")))
        XCTAssertThrowsError(try safetyGuard.check(home.appendingPathComponent(".gradle")))
        XCTAssertThrowsError(try safetyGuard.check(URL(fileURLWithPath: "/")))
        XCTAssertThrowsError(try safetyGuard.check(URL(fileURLWithPath: "/usr/local")))
        XCTAssertThrowsError(try safetyGuard.check(projects.appendingPathComponent("app/.git/objects")))
        XCTAssertNoThrow(try safetyGuard.check(projects.appendingPathComponent("app/build")))
        XCTAssertNoThrow(try safetyGuard.check(home.appendingPathComponent(".gradle/caches/8.10")))
    }

    func testGuardIgnoresUpperAndLowerCase() {
        let safetyGuard = SafetyGuard(homeDirectory: home)
        XCTAssertThrowsError(try safetyGuard.check(home.appendingPathComponent("library/CACHES")))
        XCTAssertThrowsError(try safetyGuard.check(URL(fileURLWithPath: "/OPT/Homebrew/var")))
        XCTAssertThrowsError(try safetyGuard.check(projects.appendingPathComponent("app/.Git/objects")))
    }

    func testGuardRefusesProjectRoots() {
        let safetyGuard = SafetyGuard(homeDirectory: home)
        for name in SweepEngine.defaultRootNames {
            XCTAssertThrowsError(try safetyGuard.check(home.appendingPathComponent(name)), "~/\(name)")
        }
    }

    /// Most Macs treat ~/documents and ~/Documents as the same folder.
    func testARuleWithMistypedCaseCantRemoveAProtectedFolder() async throws {
        let thesis = try file("Documents/thesis.txt", size: 2_000)
        let typo = JSONRuleProvider(specs: [RuleSpec(id: "typo", paths: ["~/documents"])])
        let sweeper = engine(extra: [typo])
        let report = try await scan(sweeper, ruleIDs: ["typo"])

        _ = try await sweeper.cleanResult(for: report.findings, mode: .delete, within: report.options)

        XCTAssertTrue(exists(thesis))
    }

    // MARK: - The limit of cleaning

    func testCleaningIsLimitedToTheRulesOfTheOptions() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let found = try await scan(sweeper, ruleIDs: ["node-modules", "swift-build", "xcode-derived-data"]).findings

        let onlyBuilds = ScanOptions(projectRoots: [projects], ruleIDs: ["swift-build"])
        let byID = try await sweeper.cleanResult(for: found, mode: .delete, within: onlyBuilds)
        XCTAssertEqual(byID.cleanedSteps, 1)
        XCTAssertEqual(Set(byID.failures.map { $0.reason }), [
            "node-modules isn't one of the rules to clean with", "xcode-derived-data isn't one of the rules to clean with",
        ])
        let onlyDocker = ScanOptions(projectRoots: [projects], ecosystems: [.docker])
        let byEcosystem = try await sweeper.cleanResult(for: found, mode: .delete, within: onlyDocker)
        XCTAssertEqual(byEcosystem.cleanedSteps, 0)
        XCTAssertFalse(exists(projects.appendingPathComponent("tool/.build")))
        XCTAssertTrue(exists(projects.appendingPathComponent("shop/node_modules/left-pad/index.js")))
        XCTAssertTrue(exists(home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppA-abc/Build/app.o")))
    }

    func testCleaningIsLimitedToTheProjectFolders() async throws {
        for folder in ["Developer/shop", "Developer-old/shop", "Documents/shop"] {
            try file("\(folder)/package.json")
            try file("\(folder)/node_modules/left-pad/index.js")
        }
        let everywhere = ["Developer", "Developer-old", "Documents"].map { home.appendingPathComponent($0) }
        let sweeper = engine()
        let found = try await sweeper.report(for: ScanOptions(projectRoots: everywhere, ruleIDs: ["node-modules"])).findings
        XCTAssertEqual(found.count, 3)

        let nowhere = try await sweeper.cleanResult(for: found, mode: .delete, within: ScanOptions(projectRoots: []))
        XCTAssertEqual(nowhere.failures.count, 3)
        // Nil means the usual folders, and ~/Developer is one. A folder that is itself the project counts too.
        for roots in [nil, [projects.appendingPathComponent("shop")]] as [[URL]?] {
            try file("Developer/shop/node_modules/left-pad/index.js")
            let result = try await sweeper.cleanResult(for: found, mode: .delete, within: ScanOptions(projectRoots: roots))
            XCTAssertEqual(result.failures.map { $0.reason }, Array(repeating: "it isn't in one of the project folders", count: 2))
            XCTAssertFalse(exists(projects.appendingPathComponent("shop/node_modules")))
        }
        XCTAssertTrue(exists(home.appendingPathComponent("Developer-old/shop/node_modules/left-pad/index.js")))
        XCTAssertTrue(exists(home.appendingPathComponent("Documents/shop/node_modules/left-pad/index.js")))
    }

    func testCleaningLeavesExcludedFoldersAlone() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let found = try await scan(sweeper, ruleIDs: ["node-modules", "gradle-build", "swift-build"]).findings
        let excluded = ["shop", "kmp/shared/build/classes"].map { projects.appendingPathComponent($0) }
        let options = ScanOptions(projectRoots: [projects], excludedFolders: excluded)

        let result = try await sweeper.cleanResult(for: found, mode: .delete, within: options)

        XCTAssertEqual(result.cleanedSteps, 1)
        XCTAssertEqual(result.failures.map { $0.reason }, Array(repeating: "it's in an excluded folder, or holds one", count: 2))
        XCTAssertTrue(exists(projects.appendingPathComponent("shop/node_modules/left-pad/index.js")))
        XCTAssertTrue(exists(projects.appendingPathComponent("kmp/shared/build/classes/Main.class")))
    }

    /// The project moves away after the scan, and a link takes its place.
    func testALinkCantLeadCleaningOutOfTheProjectFolders() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let found = try await scan(sweeper, ruleIDs: ["swift-build"]).findings
        let moved = root.appendingPathComponent("elsewhere/tool")
        try FileManager.default.moveItem(at: projects.appendingPathComponent("tool"), to: moved)
        try FileManager.default.createSymbolicLink(at: projects.appendingPathComponent("tool"), withDestinationURL: moved)

        let result = try await sweeper.cleanResult(for: found, mode: .delete, within: ScanOptions(projectRoots: [projects]))

        XCTAssertEqual(result.failures.map { $0.reason }, ["it isn't in one of the project folders"])
        XCTAssertTrue(exists(moved.appendingPathComponent(".build/debug/tool")))
    }

    func testAProjectFolderMayItselfBeBehindALink() async throws {
        try file("elsewhere/code/shop/package.json", in: root)
        try file("elsewhere/code/shop/node_modules/left-pad/index.js", in: root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("disk"),
            withDestinationURL: root.appendingPathComponent("elsewhere")
        )
        let options = ScanOptions(projectRoots: [home.appendingPathComponent("disk/code")], ruleIDs: ["node-modules"])
        let sweeper = engine()
        let found = try await sweeper.report(for: options).findings

        let result = try await sweeper.cleanResult(for: found, mode: .delete, within: options)

        XCTAssertEqual(result.cleanedSteps, 1, "\(result.failures)")
    }

    func testWhatIsGoneByThenSaysSoAndTheRestGoesOn() async throws {
        try makeFakeMachine()
        let sweeper = engine()
        let report = try await scan(sweeper, ruleIDs: ["xcode-derived-data", "swift-build"])
        let derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        try FileManager.default.removeItem(at: derivedData.appendingPathComponent("AppA-abc"))
        try FileManager.default.removeItem(at: projects.appendingPathComponent("tool/.build"))

        let result = try await sweeper.cleanResult(for: report.findings, mode: .delete, within: report.options)

        XCTAssertEqual(result.failures.map { $0.reason }, ["it isn't there anymore", "it isn't there anymore"])
        XCTAssertFalse(exists(derivedData.appendingPathComponent("AppB-def")))
    }

    /// A folder goes piece by piece, up to the first one that can't. A file goes as a whole or not at all.
    func testAFolderThatCantBeDeletedSaysThatAPartMayBeGone() async throws {
        try file("Developer/shop/package.json")
        for name in ["a", "b", "c"] { try file("Developer/shop/node_modules/\(name)/index.js") }
        try file("Library/Logs/MyApp/today.log")
        let logs = JSONRuleProvider(specs: [RuleSpec(id: "my-app-logs", paths: ["~/Library/Logs/MyApp"], clean: "contents")])
        let sweeper = engine(extra: [logs])
        let report = try await scan(sweeper, ruleIDs: ["node-modules", "my-app-logs"])
        for folder in ["Developer/shop/node_modules/b", "Library/Logs/MyApp"] { try lock(folder, .init(value: 0o555)) }

        let result = try await sweeper.cleanResult(for: report.findings, mode: .delete, within: report.options)

        XCTAssertEqual(result.cleanedSteps, 0)
        let reasons = Dictionary(uniqueKeysWithValues: result.failures.map { (URL(fileURLWithPath: $0.target).lastPathComponent, $0.reason) })
        XCTAssertEqual(reasons.mapValues { $0.hasSuffix("Part of it may be gone.") }, ["node_modules": true, "today.log": false], "\(reasons)")
    }

    // MARK: - Folders that can't be read

    func testFoldersThatCantBeOpenedAreInTheReport() async throws {
        try makeFakeMachine()
        try file("Closed/app/package.json")
        try file("Developer/shop/secret/package.json")
        try file(".gradle/caches/modules-2/lib.jar")
        try file("Library/Android/sdk/system-images/notes.txt")
        let locked = [
            "Closed", "Developer/shop/secret", ".gradle/caches", "Developer/tool/.build", "Library/Developer/Xcode/DerivedData/AppA-abc",
        ]
        for folder in locked { try lock(folder) }
        let roots = ["Developer", "Closed", "Gone"].map { home.appendingPathComponent($0) }
        // ~/.konan/dependencies isn't there, which is normal.
        let ids: Set = [
            "node-modules", "gradle-caches", "swift-build", "xcode-derived-data", "konan-dependencies", "android-system-images",
        ]

        let report = try await engine().report(for: ScanOptions(projectRoots: roots, ruleIDs: ids))

        XCTAssertEqual(unread(report), (locked.map { "\($0) noPermission" } + ["Gone notFound"]).sorted())
        let found = report.findings.map { relative($0.location) }.sorted()
        XCTAssertEqual(found, ["Developer/shop/node_modules", "Library/Developer/Xcode/DerivedData"])
    }

    /// In a locked folder, everything looks as if it isn't there.
    func testAPlaceInsideALockedFolderIsNotTakenAsMissing() async throws {
        try makeFakeMachine()
        try file(".gradle/caches/modules-2/lib.jar")
        try file("Closed/code/app/package.json")
        try lock(".gradle")
        try lock("Closed")

        let options = ScanOptions(projectRoots: [home.appendingPathComponent("Closed/code")], ruleIDs: ["node-modules", "gradle-caches"])
        let report = try await engine().report(for: options)

        XCTAssertEqual(unread(report), [".gradle noPermission", "Closed/code noPermission"])
    }

    /// People move a big folder to another disk, and leave a link in its place. Rules find nothing behind it.
    func testALinkInAPlaceIsInTheReport() async throws {
        try file("elsewhere/Developer/Xcode/DerivedData/App/app.o", in: root)
        try file("elsewhere/code/shop/package.json", in: root)
        try file("elsewhere/code/shop/node_modules/left-pad/index.js", in: root)
        try file("elsewhere/Idea/index", in: root)
        try file("Library/Caches/JetBrains/Rider/index")
        try link("Library/Developer", to: "elsewhere/Developer")
        try link("Old", to: "elsewhere/code")
        // Its disk isn't connected.
        try link(".gradle/caches", to: "elsewhere/gone")
        // What * matches is only an entry of a folder that was read.
        try link("Library/Caches/JetBrains/Idea", to: "elsewhere/Idea")
        let ids: Set = ["xcode-derived-data", "gradle-caches", "ide-caches", "node-modules"]

        let report = try await engine().report(for: ScanOptions(projectRoots: [home.appendingPathComponent("Old")], ruleIDs: ids))

        XCTAssertEqual(unread(report), [".gradle/caches link", "Library/Developer link", "Old link"])
        XCTAssertEqual(report.findings.map { relative($0.location) }, ["Library/Caches/JetBrains/Rider"])
    }

    func testExcludedFoldersAreNotMissed() async throws {
        try makeFakeMachine()
        try file("Developer/shop/secret/package.json")
        try lock("Developer/shop/secret")
        let excluded = [projects.appendingPathComponent("shop/secret")]
        let options = ScanOptions(projectRoots: [projects], excludedFolders: excluded, ruleIDs: ["node-modules"])

        let report = try await engine().report(for: options)

        XCTAssertEqual(unread(report), [])
    }

    // MARK: - Tools

    func testDockerSizesComeFromDockerSystemDF() async throws {
        let rows = [
            #"{"Active":"2","Reclaimable":"1.2GB (45%)","Size":"2.6GB","TotalCount":"10","Type":"Images"}"#,
            #"{"Active":"0","Reclaimable":"0B (0%)","Size":"12kB","TotalCount":"3","Type":"Containers"}"#,
            #"{"Active":"1","Reclaimable":"512MB (50%)","Size":"1GB","TotalCount":"4","Type":"Local Volumes"}"#,
            #"{"Active":"0","Reclaimable":"3.4GB","Size":"3.4GB","TotalCount":"50","Type":"Build Cache"}"#,
        ].joined(separator: "\n")
        let sweeper = engine(commands: docker(on: "unix:///var/run/docker.sock", rows))

        let report = try await sweeper.report(for: ScanOptions(projectRoots: [], ecosystems: [.docker]))

        var bytes: [String: Int64] = [:]
        for finding in report.findings { bytes[finding.rule.id] = finding.usage.bytes }
        XCTAssertEqual(bytes, [
            "docker-images": 1_200_000_000,
            "docker-volumes": 512_000_000,
            "docker-build-cache": 3_400_000_000,
        ])
    }

    func testMissingDockerIsSilentButStoppedDockerIsAnIssue() async throws {
        let options = ScanOptions(projectRoots: [], ecosystems: [.docker])

        let missing = try await engine().report(for: options)
        XCTAssertTrue(missing.findings.isEmpty)
        XCTAssertTrue(missing.issues.isEmpty)

        var commands = docker(on: "unix:///var/run/docker.sock", "")
        commands[Self.dockerDF] = CommandOutput(status: 1, output: "Cannot connect to the Docker daemon. Is the docker daemon running?")
        let report = try await engine(commands: commands).report(for: options)
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertEqual(report.issues.count, 4)
        XCTAssertTrue(report.issues.allSatisfy { $0.reason.contains("Cannot connect") }, "\(report.issues)")
    }

    /// `docker` works with whatever its context or DOCKER_HOST says, and that can be a server.
    func testDockerOnAnotherMachineIsLeftAlone() async throws {
        let images = #"{"Reclaimable":"1.2GB","Type":"Images"}"#
        let options = ScanOptions(projectRoots: [], ecosystems: [.docker])
        let here = engine(commands: docker(on: "unix:///Users/me/.docker/run/docker.sock", images))
        let found = try await here.report(for: options).findings
        XCTAssertEqual(found.map { $0.rule.id }, ["docker-images"])

        let there = engine(commands: docker(on: "ssh://me@server", images))
        let report = try await there.report(for: options)
        XCTAssertEqual(report.findings, [])
        XCTAssertEqual(Set(report.issues.map { $0.reason }), ["Docker works with another machine: ssh://me@server"])

        // Switched after the scan.
        let refused = try await there.cleanResult(for: found, mode: .delete, within: options)
        XCTAssertEqual(refused.cleanedSteps, 0)
        XCTAssertEqual(refused.failures.map { $0.reason }, ["Docker works with another machine: ssh://me@server"])
        let cleaned = try await here.cleanResult(for: found, mode: .delete, within: options)
        XCTAssertEqual(cleaned, CleanResult(freedBytes: 1_200_000_000, cleanedSteps: 1))
    }

    func testACommandRunsOnlyWhileItsToolHasSomethingToClean() async throws {
        let options = ScanOptions(projectRoots: [], ecosystems: [.docker])
        let host = "unix:///var/run/docker.sock"
        let found = try await engine(commands: docker(on: host, #"{"Reclaimable":"1.2GB","Type":"Images"}"#)).report(for: options).findings

        let result = try await engine(commands: docker(on: host, #"{"Reclaimable":"0B","Type":"Images"}"#))
            .cleanResult(for: found, mode: .delete, within: options)

        XCTAssertEqual(result.failures.map { $0.reason }, ["there's nothing left to clean"])
        XCTAssertEqual(result.cleanedSteps, 0)
    }

    func testDockerSizeParsing() {
        XCTAssertEqual(DockerSystemDF.parseSize("1.2GB (45%)"), 1_200_000_000)
        XCTAssertEqual(DockerSystemDF.parseSize("12.3kB"), 12_300)
        XCTAssertEqual(DockerSystemDF.parseSize("0B"), 0)
    }

    // MARK: - Notes

    /// An app shows the notes too, and there the options of the command mean nothing.
    func testNotesNameNoOptionOfTheCommand() {
        let options = ["--older-than", "--only", "--root", "--depth", "--level", "--trash", "--dry-run", "--config"]
        let rules = BuiltInRules().rules().map { $0.info }

        XCTAssertEqual(rules.filter { rule in options.contains { rule.note.contains($0) } }.map { $0.id }, [])
        XCTAssertEqual(rules.filter { $0.commandLineNote?.contains("--older-than") == true }.map { $0.id }, [
            "xcode-derived-data", "xcode-archives", "gradle-wrapper-dists", "konan-toolchains", "konan-dependencies", "node-modules",
            "ide-caches",
        ])
    }

    // MARK: - Custom rules and reports

    func testCustomRulesFromJSON() async throws {
        try file("Library/Logs/MyApp/today.log", size: 4_000)
        try file("Library/Logs/MyApp/settings.json", size: 4_000)
        let json = #"""
        [ { "id": "my-app-logs", "title": "MyApp logs", "safety": "safe",
            "paths": ["~/Library/Logs/MyApp"], "clean": "contents", "matching": "*.log" } ]
        """#
        let provider = try JSONRuleProvider(data: Data(json.utf8))

        let report = try await scan(engine(extra: [provider]), ruleIDs: ["my-app-logs"])

        XCTAssertEqual(report.findings.first?.items.map { $0.url.lastPathComponent }, ["today.log"])
        XCTAssertEqual(report.findings.first?.rule.ecosystem, .custom)
    }

    func testBadCustomRulesExplainThemselves() {
        XCTAssertThrowsError(try RuleSpec(id: "oops", paths: ["~/x"], clean: "truncate").makeRule())
        XCTAssertThrowsError(try RuleSpec(id: "sneaky", projectFolder: "../..", markers: ["package.json"]).makeRule())
        XCTAssertThrowsError(try RuleSpec(id: "nowhere").makeRule())
    }

    func testACustomRuleWithAnUnknownSettingIsRefused() {
        // Without `matching`, this rule would empty the whole folder and not only delete its logs.
        let json = #"""
        [ { "id": "my-app-logs", "paths": ["~/Library/Logs/MyApp"], "clean": "contents", "matchng": "*.log" } ]
        """#

        XCTAssertThrowsError(try JSONRuleProvider(data: Data(json.utf8))) { error in
            let reason = error.localizedDescription
            XCTAssertTrue(reason.contains("my-app-logs") && reason.contains("matchng"), reason)
        }
    }

    func testEverySettingOfACustomRuleIsRead() throws {
        let spec = RuleSpec(
            id: "every", title: "Every setting", ecosystem: .node, safety: .review, paths: ["~/a"], projectFolder: "b",
            markers: ["c"], clean: "contents", matching: "*.d", note: "e"
        )

        XCTAssertEqual(try JSONDecoder().decode(RuleSpec.self, from: JSONEncoder().encode(spec)), spec)
    }

    func testDuplicateRuleIDsAreRejected() {
        let copy = JSONRuleProvider(specs: [RuleSpec(id: "xcode-derived-data", paths: ["~/x"])])
        XCTAssertThrowsError(try engine(extra: [copy]).rules())
    }

    func testReportsRoundTripThroughJSON() async throws {
        try makeFakeMachine()
        let report = try await scan(engine())

        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(ScanReport.self, from: data)

        XCTAssertEqual(decoded, report)
    }

    // MARK: - Helpers

    private static let dockerDF = "docker system df --format {{json .}}"

    /// The answers of `docker` when it works with `host`, with these rows of `docker system df`.
    private func docker(on host: String, _ rows: String) -> [String: CommandOutput] {
        [
            "docker context inspect --format {{.Endpoints.docker.Host}}": CommandOutput(status: 0, output: host + "\n"),
            Self.dockerDF: CommandOutput(status: 0, output: rows),
            "docker image prune --all --force": CommandOutput(status: 0, output: "Total reclaimed space: 1.2GB"),
        ]
    }

    /// A small dev machine: Xcode, a Rails app with JavaScript, a KMP app, a Swift package,
    /// and a symlinked node_modules that must never be followed.
    private func makeFakeMachine() throws {
        try file("Library/Developer/Xcode/DerivedData/AppA-abc/Build/app.o", size: 50_000)
        try file("Library/Developer/Xcode/DerivedData/AppB-def/Build/app.o", size: 80_000)

        try file("Developer/shop/Gemfile")
        try file("Developer/shop/config/application.rb")
        try file("Developer/shop/package.json")
        try file("Developer/shop/log/development.log", size: 30_000)
        try file("Developer/shop/log/.keep", size: 0)
        try file("Developer/shop/tmp/cache/bootsnap/compile-cache", size: 20_000)
        try file("Developer/shop/node_modules/left-pad/index.js", size: 5_000)

        try file("Developer/kmp/settings.gradle.kts")
        try file("Developer/kmp/build.gradle.kts")
        try file("Developer/kmp/.gradle/8.10/fileHashes.bin", size: 7_000)
        try file("Developer/kmp/.kotlin/sessions/session.salive", size: 1_000)
        try file("Developer/kmp/shared/build.gradle.kts")
        try file("Developer/kmp/shared/build/classes/Main.class", size: 40_000)
        try file("Developer/kmp/iosApp/Podfile")
        try file("Developer/kmp/iosApp/Pods/Thing/Thing.m", size: 9_000)

        try file("Developer/tool/Package.swift")
        try file("Developer/tool/.build/debug/tool", size: 60_000)

        try file("elsewhere/node_modules/precious.js", size: 10_000, in: root)
        try file("Developer/linked/package.json")
        try FileManager.default.createSymbolicLink(
            at: projects.appendingPathComponent("linked/node_modules"),
            withDestinationURL: root.appendingPathComponent("elsewhere/node_modules")
        )
    }

    /// Rules that only look inside the fake home folder, so the real machine never shows up.
    private var hermeticRuleIDs: Set<String> {
        var ids = Set<String>()
        for rule in BuiltInRules().rules() {
            if rule is any ProjectRule {
                ids.insert(rule.info.id)
            } else if let pathRule = rule as? any PathRule, pathRule.paths.allSatisfy({ $0.hasPrefix("~") }) {
                ids.insert(rule.info.id)
            }
        }
        return ids
    }

    private func engine(commands: [String: CommandOutput] = [:], extra: [any RuleProvider] = []) -> SweepEngine {
        let providers: [any RuleProvider] = [BuiltInRules()] + extra
        return SweepEngine(
            providers: providers,
            fileSystem: LocalFileSystem(homeDirectory: home),
            commands: FakeCommands(responses: commands)
        )
    }

    private func scan(_ sweeper: SweepEngine, ruleIDs: Set<String>? = nil, olderThanDays: Int? = nil) async throws -> ScanReport {
        let options = ScanOptions(projectRoots: [projects], ruleIDs: ruleIDs ?? hermeticRuleIDs, olderThanDays: olderThanDays)
        return try await sweeper.report(for: options)
    }

    @discardableResult
    private func file(_ path: String, size: Int = 1_000, in base: URL? = nil) throws -> URL {
        let url = (base ?? home).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 65, count: size).write(to: url)
        return url
    }

    /// Takes away permissions of a folder in the made-up home until the test ends: all, or those that `permissions` leaves out.
    private func lock(_ path: String, _ permissions: NSNumber = 0) throws {
        let folder = home.appendingPathComponent(path).path
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder)
        addTeardownBlock { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
    }

    /// Puts a link in the made-up home, to a place beside that home.
    private func link(_ path: String, to target: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: root.appendingPathComponent(target))
    }

    private func unread(_ report: ScanReport) -> [String] { report.unreadFolders.map { "\(relative($0.url)) \($0.reason)" } }

    /// Sets the modification date of a folder and everything in it.
    private func backdate(_ url: URL, days: Double) throws {
        let date = Date().addingTimeInterval(-days * 86_400)
        var paths = [url.path]
        if let walker = FileManager.default.enumerator(atPath: url.path) {
            for case let relativePath as String in walker {
                paths.append(url.appendingPathComponent(relativePath).path)
            }
        }
        for path in paths {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func relative(_ url: URL?) -> String {
        guard let path = url?.path else { return "-" }
        let prefix = home.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

/// A disk with only these folders on it, for places outside the home folder.
private struct FakeDisk: FileSystemReading {
    let folders: [URL]
    let homeDirectory = URL(fileURLWithPath: "/Users/test")

    func kind(of url: URL) -> ItemKind? {
        folders.contains { $0.pathComponents.starts(with: url.pathComponents) } ? .directory : nil
    }

    func contentsOfDirectory(at url: URL) throws -> [URL] {
        let depth = url.pathComponents.count
        return folders
            .filter { $0.pathComponents.count > depth && $0.pathComponents.starts(with: url.pathComponents) }
            .map { url.appendingPathComponent($0.pathComponents[depth]) }
    }

    func usage(of url: URL) async throws -> DiskUsage { DiskUsage(bytes: 1_000, lastModified: nil) }
}

/// The real disk, but every measurement takes a moment, so ones that overlap can be counted.
private struct SlowDisk: FileSystemReading {
    let disk: LocalFileSystem
    let gauge = Gauge()

    actor Gauge {
        private var running = 0
        private(set) var most = 0

        func enter() {
            running += 1
            most = max(most, running)
        }

        func leave() { running -= 1 }
    }

    var homeDirectory: URL { disk.homeDirectory }
    func kind(of url: URL) -> ItemKind? { disk.kind(of: url) }
    func contentsOfDirectory(at url: URL) throws -> [URL] { try disk.contentsOfDirectory(at: url) }

    func usage(of url: URL) async throws -> DiskUsage {
        await gauge.enter()
        try await Task.sleep(for: .milliseconds(50))
        await gauge.leave()
        return try await disk.usage(of: url)
    }
}

/// Commands with canned answers. Anything unknown behaves like a tool that isn't installed.
private struct FakeCommands: CommandRunning {
    var responses: [String: CommandOutput]

    func run(_ command: [String], timeout: Duration) async throws -> CommandOutput {
        responses[command.joined(separator: " ")] ?? CommandOutput(status: 127, output: "env: \(command[0]): No such file or directory")
    }
}
