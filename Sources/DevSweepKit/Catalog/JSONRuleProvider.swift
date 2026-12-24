import Foundation

/// Rules written as JSON, so a config file or an app's settings can add folders to watch.
///
///     [
///       { "id": "fastlane-output", "title": "fastlane test output", "safety": "safe",
///         "projectFolder": "fastlane/test_output", "markers": ["fastlane/Fastfile"] },
///       { "id": "my-app-logs", "paths": ["~/Library/Logs/MyApp"],
///         "clean": "contents", "matching": "*.log" }
///     ]
public struct JSONRuleProvider: RuleProvider {
    public var specs: [RuleSpec]

    public init(specs: [RuleSpec]) {
        self.specs = specs
    }

    public init(data: Data) throws {
        self.specs = try JSONDecoder().decode([RuleSpec].self, from: data)
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public func rules() throws -> [any CleanupRule] {
        try specs.map { try $0.makeRule() }
    }
}

/// One custom rule. Give it `paths`, or a `projectFolder` with `markers`.
public struct RuleSpec: Codable, Sendable, Hashable {
    public var id: String
    public var title: String?
    /// Defaults to `custom`.
    public var ecosystem: Ecosystem?
    /// Defaults to `caution`.
    public var safety: Safety?
    /// Fixed places; `~` and `*` work.
    public var paths: [String]?
    /// Or a folder inside your projects, e.g. "fastlane/test_output"…
    public var projectFolder: String?
    /// …next to one of these files, e.g. "fastlane/Fastfile".
    public var markers: [String]?
    /// "delete" (the default), "contents", "truncate" or "report".
    public var clean: String?
    /// Glob for "contents" and "truncate", e.g. "*.log".
    public var matching: String?
    public var note: String?

    public init(
        id: String,
        title: String? = nil,
        ecosystem: Ecosystem? = nil,
        safety: Safety? = nil,
        paths: [String]? = nil,
        projectFolder: String? = nil,
        markers: [String]? = nil,
        clean: String? = nil,
        matching: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.title = title
        self.ecosystem = ecosystem
        self.safety = safety
        self.paths = paths
        self.projectFolder = projectFolder
        self.markers = markers
        self.clean = clean
        self.matching = matching
        self.note = note
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, ecosystem, safety, paths, projectFolder, markers, clean, matching, note
    }

    /// A setting as it's written, even if a rule has no such setting.
    private struct WrittenKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Refuses a setting that a rule doesn't have. With a misspelled `matching`, a rule would clean
    /// a whole folder, and not only some of its files.
    public init(from decoder: any Decoder) throws {
        let settings = try decoder.container(keyedBy: CodingKeys.self)
        id = try settings.decode(String.self, forKey: .id)
        title = try settings.decodeIfPresent(String.self, forKey: .title)
        ecosystem = try settings.decodeIfPresent(Ecosystem.self, forKey: .ecosystem)
        safety = try settings.decodeIfPresent(Safety.self, forKey: .safety)
        paths = try settings.decodeIfPresent([String].self, forKey: .paths)
        projectFolder = try settings.decodeIfPresent(String.self, forKey: .projectFolder)
        markers = try settings.decodeIfPresent([String].self, forKey: .markers)
        clean = try settings.decodeIfPresent(String.self, forKey: .clean)
        matching = try settings.decodeIfPresent(String.self, forKey: .matching)
        note = try settings.decodeIfPresent(String.self, forKey: .note)

        let written = try decoder.container(keyedBy: WrittenKey.self).allKeys.map { $0.stringValue }
        if let unknown = written.filter({ CodingKeys(stringValue: $0) == nil }).min() {
            let known = CodingKeys.allCases.map { $0.rawValue }.joined(separator: ", ")
            throw SweepError.invalidRule("\(id): unknown setting \"\(unknown)\". Use one of: \(known).")
        }
    }

    public func makeRule() throws -> any CleanupRule {
        guard !id.isEmpty, !id.contains(" ") else {
            throw SweepError.invalidRule("Rule ids can't be empty or contain spaces: \"\(id)\"")
        }

        let strategy: CleanStrategy
        switch clean ?? "delete" {
        case "delete":
            strategy = .delete
        case "contents":
            strategy = .deleteContents(matching: matching)
        case "truncate":
            guard let matching else {
                throw SweepError.invalidRule("\(id): \"truncate\" needs \"matching\", e.g. \"*.log\"")
            }
            strategy = .truncate(matching: matching)
        case "report":
            strategy = .reportOnly
        case let other:
            throw SweepError.invalidRule("\(id): unknown clean \"\(other)\". Use delete, contents, truncate or report.")
        }

        let info = RuleInfo(
            id: id,
            title: title ?? id,
            ecosystem: ecosystem ?? .custom,
            safety: safety ?? .caution,
            strategy: strategy,
            note: note ?? ""
        )

        if let paths, !paths.isEmpty {
            return FixedPathsRule(info, paths: paths)
        }
        if let folder = projectFolder, let markers, !markers.isEmpty {
            let parts = folder.split(separator: "/")
            guard !folder.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." }) else {
                throw SweepError.invalidRule("\(id): projectFolder must be a folder inside the project, like \"build\"")
            }
            return ProjectFolderRule(info, folder: folder, markers: markers)
        }
        throw SweepError.invalidRule("\(id): give it \"paths\", or a \"projectFolder\" with \"markers\"")
    }
}
