import DevSweepKit
import XCTest
@testable import devsweep

/// What `devsweep clean` shows before it asks for confirmation.
final class PlanTests: XCTestCase {
    func testPlanListsEveryPathItWillRemove() {
        let paths = (1...5).map { "/code/app\($0)/node_modules" }
        let findings = paths.map { finding("node-modules", .delete, at: $0) }

        let plan = Output.plan(findings, trash: false, dryRun: false)

        for path in paths {
            XCTAssertTrue(plan.contains(path), "\(path) isn't in the plan:\n\(plan)")
        }
    }

    func testPlanSaysWhatCantGoToTheTrash() {
        let logs = finding("rails-logs", .truncate(matching: "*.log"), at: "/code/shop/log/development.log")

        let plan = Output.plan([logs], trash: true, dryRun: false)

        XCTAssertTrue(plan.contains("for good"), plan)
        XCTAssertFalse(plan.contains("(moved to the Trash)"), plan)
    }

    func testCautionDoesntRemoveStoppedContainers() {
        let findings = DockerRules().rules().map { rule in
            Finding(rule: rule.info, location: nil, items: [], usage: DiskUsage(bytes: 1_000, lastModified: nil))
        }

        let plan = Output.plan(Clean.pick(from: findings, upTo: .caution), trash: false, dryRun: false)

        XCTAssertTrue(plan.contains("docker image prune"), plan)
        // What a container saved outside a volume can't come back.
        XCTAssertFalse(plan.contains("docker container prune"), plan)
    }

    func testFoldersThatCouldntBeReadAreNamedWithTheirReason() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let text = Output.unread([
            UnreadFolder(url: home.appendingPathComponent("Old/Projects"), reason: .notFound),
            UnreadFolder(url: URL(fileURLWithPath: "/code/locked"), reason: .noPermission),
            UnreadFolder(url: home.appendingPathComponent(".gradle"), reason: .link),
        ])

        XCTAssertTrue(text.contains("~/Old/Projects: not found"), text)
        XCTAssertTrue(text.contains("/code/locked: no permission"), text)
        XCTAssertTrue(text.contains("~/.gradle: a link, and a scan doesn't follow links"), text)
    }

    func testTheCommandPrintsWhatOnlyItNeeds() throws {
        let rule = try XCTUnwrap(BuiltInRules().rules().first { $0.info.id == "node-modules" }).info
        XCTAssertEqual(Output.note(of: rule), "Restore with npm, yarn or pnpm install. --older-than 30 skips anything installed in the last month.")
    }

    private func finding(_ id: String, _ strategy: CleanStrategy, at path: String) -> Finding {
        let usage = DiskUsage(bytes: 1_000, lastModified: nil)
        let url = URL(fileURLWithPath: path)
        let rule = RuleInfo(id: id, title: id, ecosystem: .custom, safety: .safe, strategy: strategy)
        return Finding(rule: rule, location: url, items: [Finding.Item(url: url, usage: usage)], usage: usage)
    }
}
