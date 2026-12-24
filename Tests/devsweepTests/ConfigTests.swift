import DevSweepKit
import XCTest
@testable import devsweep

/// What `devsweep` takes from its config file. A misspelled setting has to stop it, because a misspelled `exclude`
/// would protect nothing. An excluded folder that isn't there only gets a message: its disk may not be connected.
final class ConfigTests: XCTestCase {
    func testTheConfigFileSetsWhatAScanLooksAt() throws {
        let options = try read(#"""
        { "projectRoots": ["/code"], "exclude": ["/code/keep"], "maxDepth": 3, "disabledRules": ["maven-local"],
          "rules": [ { "id": "my-app-logs", "paths": ["~/Library/Logs/MyApp"] } ] }
        """#).options

        XCTAssertEqual(options.projectRoots?.map { $0.path }, ["/code"])
        XCTAssertEqual(options.excludedFolders.map { $0.path }, ["/code/keep"])
        XCTAssertEqual(options.maxDepth, 3)
        XCTAssertEqual(options.ruleIDs?.contains("my-app-logs"), true)
        XCTAssertEqual(options.ruleIDs?.contains("maven-local"), false)
    }

    func testAnUnknownSettingStops() {
        assertStops(#"{ "excluded": ["/code/keep"] }"#, naming: "excluded")
    }

    func testAnUnknownSettingInARuleStops() {
        // Without `clean`, this rule would delete the folder that it should only measure.
        assertStops(#"{ "rules": [ { "id": "my-app", "paths": ["~/MyApp"], "claen": "report" } ] }"#, naming: "claen")
    }

    func testAnUnknownDisabledRuleStops() {
        assertStops(#"{ "disabledRules": ["maven-locla"] }"#, naming: "maven-locla")
    }

    func testTheListOfRulesGoesOnWithAnUnknownDisabledRule() {
        // It's where people look up the right id.
        XCTAssertNoThrow(try Setup(rules: ruleOptions(#"{ "disabledRules": ["maven-locla"] }"#)))
    }

    func testAnExcludedFolderThatIsntThereIsNamed() throws {
        let folder = try makeFolder("keep")

        let options = try read(#"{ "exclude": ["\#(folder.path)/keep", "\#(folder.path)/kep"] }"#).options

        let text = try XCTUnwrap(Output.missingExclusions(of: options))
        XCTAssertTrue(text.contains("\(folder.path)/kep"), text)
        XCTAssertFalse(text.contains("\(folder.path)/keep"), text)
    }

    func testNothingIsSaidWhenAllExcludedFoldersAreThere() throws {
        let folder = try makeFolder("keep")

        let options = try read(#"{ "exclude": ["\#(folder.path)/keep"] }"#).options

        XCTAssertNil(Output.missingExclusions(of: options))
    }

    func testAnExcludedFolderInALockedFolderIsNotTakenAsMissing() throws {
        let folder = try makeFolder("locked/keep")
        let locked = folder.appendingPathComponent("locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        addTeardownBlock { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }

        let options = try read(#"{ "exclude": ["\#(locked)/keep"] }"#).options

        // Nobody can tell whether it's there, and a scan can't look into the locked folder either.
        XCTAssertNil(Output.missingExclusions(of: options))
    }

    /// A temporary folder with this folder in it.
    private func makeFolder(_ path: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devsweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// What a scan gets with this config file.
    private func read(_ json: String) throws -> Setup {
        try Setup(rules: ruleOptions(json), scope: ScopeOptions.parse([]))
    }

    private func ruleOptions(_ json: String) throws -> RuleOptions {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("devsweep-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: file)
        addTeardownBlock { try FileManager.default.removeItem(at: file) }
        return try RuleOptions.parse(["--config", file.path])
    }

    private func assertStops(_ json: String, naming typo: String, line: UInt = #line) {
        XCTAssertThrowsError(try read(json), line: line) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains(typo), message, line: line)
            XCTAssertFalse(message.contains("invalidRule("), "It's for people, not for Swift: \(message)", line: line)
        }
    }
}
