import ArgumentParser
import DevSweepKit
import Foundation

private let ecosystemNames = Ecosystem.allCases.map { $0.rawValue }.joined(separator: ", ")

/// Which rules to use.
struct RuleOptions: ParsableArguments {
    @Option(
        name: .customLong("only"),
        help: ArgumentHelp("Only these ecosystems: \(ecosystemNames).", valueName: "ecosystem")
    )
    var ecosystems: [String] = []

    @Option(help: ArgumentHelp("Config file. Default: ~/.config/devsweep/config.json", valueName: "file"))
    var config: String?

    func validate() throws {
        for name in ecosystems where Ecosystem(rawValue: name) == nil {
            throw ValidationError("Unknown ecosystem '\(name)'. Use one of: \(ecosystemNames).")
        }
    }
}

/// Where to look.
struct ScopeOptions: ParsableArguments {
    @Option(
        name: .customLong("root"),
        help: ArgumentHelp(
            "A folder with projects in it. Repeat for more. Default: ~/Developer, ~/Projects, … whichever exist.",
            valueName: "folder"
        )
    )
    var roots: [String] = []

    @Option(help: ArgumentHelp("Only things unchanged for at least this many days.", valueName: "days"))
    var olderThan: Int?

    @Option(help: ArgumentHelp("How many folders deep to look for projects in each root.", valueName: "levels"))
    var depth: Int?

    func validate() throws {
        if let olderThan, olderThan < 0 {
            throw ValidationError("--older-than can't be negative.")
        }
        if let depth, depth < 0 {
            throw ValidationError("--depth can't be negative.")
        }
    }
}

/// Settings from ~/.config/devsweep/config.json. Everything in it is optional.
struct CLIConfig: Codable {
    var projectRoots: [String]?
    var exclude: [String]?
    var maxDepth: Int?
    var disabledRules: [String]?
    var rules: [RuleSpec]?

    static let defaultPath = "~/.config/devsweep/config.json"

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case projectRoots, exclude, maxDepth, disabledRules, rules
    }

    /// Stops at a setting that it doesn't know, because a misspelled `exclude` would protect nothing.
    static func load(path: String?) throws -> CLIConfig {
        let url = CLIPaths.url(path ?? defaultPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if path != nil {
                throw ValidationError("There's no config file at \(url.path).")
            }
            return CLIConfig()
        }
        let config: CLIConfig
        let written: [String: Any]
        do {
            let data = try Data(contentsOf: url)
            config = try JSONDecoder().decode(CLIConfig.self, from: data)
            written = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        } catch let error as SweepError {
            throw ValidationError("In \(url.path), \(error.localizedDescription)")
        } catch {
            throw ValidationError("Couldn't read \(url.path): \(error)")
        }
        if let unknown = written.keys.filter({ CodingKeys(stringValue: $0) == nil }).min() {
            let known = CodingKeys.allCases.map { $0.rawValue }.joined(separator: ", ")
            throw ValidationError("Unknown setting '\(unknown)' in \(url.path). Use one of: \(known).")
        }
        return config
    }
}

/// The engine and scan options described by the flags and the config file.
struct Setup {
    let engine: SweepEngine
    let options: ScanOptions

    init(rules: RuleOptions, scope: ScopeOptions? = nil) throws {
        let config = try CLIConfig.load(path: rules.config)

        var providers: [any RuleProvider] = [BuiltInRules()]
        if let specs = config.rules, !specs.isEmpty {
            providers.append(JSONRuleProvider(specs: specs))
        }
        let engine = SweepEngine(providers: providers)

        let disabled = Set(config.disabledRules ?? [])
        let ids = try Set(engine.rules().map { $0.id })
        // `devsweep rules` has no scope. It goes on, because that's where people look up the right id.
        if scope != nil, let unknown = disabled.subtracting(ids).min() {
            throw ValidationError("Unknown rule '\(unknown)' in disabledRules of the config file. Run `devsweep rules` to see them all.")
        }
        let enabledIDs = ids.subtracting(disabled)
        let flagRoots = scope?.roots ?? []
        let rootPaths = flagRoots.isEmpty ? (config.projectRoots ?? []) : flagRoots
        let ecosystems = Set(rules.ecosystems.compactMap { Ecosystem(rawValue: $0) })

        self.engine = engine
        self.options = ScanOptions(
            projectRoots: rootPaths.isEmpty ? nil : rootPaths.map { CLIPaths.url($0) },
            excludedFolders: (config.exclude ?? []).map { CLIPaths.url($0) },
            maxDepth: scope?.depth ?? config.maxDepth ?? 6,
            ecosystems: ecosystems.isEmpty ? nil : ecosystems,
            ruleIDs: disabled.isEmpty ? nil : enabledIDs,
            olderThanDays: scope?.olderThan
        )
    }
}

/// Expands `~/x` to a full path, and shortens paths in your home folder back to `~/x`.
enum CLIPaths {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func url(_ path: String) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    static func display(_ url: URL) -> String {
        display(url.path)
    }

    static func display(_ path: String) -> String {
        let homePath = home.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + String(path.dropFirst(homePath.count)) }
        return path
    }
}
