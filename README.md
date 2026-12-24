# DevSweep

Find and clean the disk space your dev tools leave behind: Xcode, Android/Gradle, Kotlin Multiplatform, Docker, Rails, Postgres, Node, Android Studio/JetBrains and Homebrew.

One Swift package, two products:

- **DevSweepKit** is the library. It scans and reports, and the consumer decides what to clean. Use it from a Mac app or your own tools.
- **devsweep** is a command-line tool built on it.

Needs macOS 13 or later. To build the command-line tool, you also need Xcode 16 or later.

## Command-line tool

```sh
git clone https://github.com/rexcosta/dev-sweep.git && cd dev-sweep
swift run devsweep                    # what's taking space (changes nothing)
swift run devsweep clean --dry-run    # what clean would do
swift run devsweep clean              # clean everything marked safe (asks first)
```

To install it, build a release binary and copy it to any folder on your PATH:

```sh
swift build -c release
cp .build/release/devsweep ~/.local/bin/
```

| Command | What it does |
|---|---|
| `devsweep` or `devsweep scan` | Shows what's taking space, grouped by ecosystem, and which folders it couldn't read. Changes nothing. |
| `devsweep clean` | Cleans every **safe** rule. Shows the list and asks first. |
| `devsweep clean --level caution` | Also cleans every **caution** rule: what costs a download or a slow build. |
| `devsweep clean <rule> …` | Cleans just those rules, **review** ones included. |
| `devsweep rules` | Lists every place it checks and what cleaning does there. |

Options:

- `--older-than <days>`: only things unchanged for that long. Docker and simulators for removed iOS versions are skipped then.
- `--only <ecosystem>`: repeatable. `xcode`, `android`, `kotlin`, `docker`, `rails`, `postgres`, `node`, `ide`, `homebrew`, `custom`.
- `--root <folder>`: where your projects are, repeatable. Default: `~/Developer`, `~/Projects`, `~/Code`, `~/AndroidStudioProjects`, `~/IdeaProjects` and a few more, whichever exist.
- `--depth <levels>`: how deep to look for projects in each root (default 6).
- `scan --details` lists every folder; `scan --json` prints the report as JSON.
- `clean --dry-run` changes nothing, `clean --trash` moves things to the Trash (logs that are emptied in place, Docker and simulators for removed iOS versions are still cleaned for good), `clean --yes` skips the question.
- `--config <file>` uses another config file.

```sh
devsweep clean xcode-derived-data --older-than 14   # keeps the projects you're working on
devsweep clean node-modules --older-than 60
devsweep clean --only docker --level caution
devsweep clean xcode-archives --older-than 365      # review rules only run when you name them
devsweep scan --json > report.json
```

### Config file

`~/.config/devsweep/config.json`. Everything in it is optional; see `config.example.json`.

```json
{
  "projectRoots": ["~/Developer", "~/work"],
  "exclude": ["~/Developer/archive"],
  "disabledRules": ["maven-local"],
  "rules": [
    { "id": "fastlane-output", "title": "fastlane test output", "safety": "safe",
      "projectFolder": "fastlane/test_output", "markers": ["fastlane/Fastfile"] },
    { "id": "my-app-logs", "title": "MyApp logs", "safety": "safe",
      "paths": ["~/Library/Logs/MyApp"], "clean": "contents", "matching": "*.log" }
  ]
}
```

A custom rule needs `paths` (`~` and `*` work), or a `projectFolder` with `markers`. `clean` is `delete` (the default), `contents`, `truncate` (needs `matching`) or `report`. `safety` defaults to `caution`.

A setting that `devsweep` doesn't know is an error, and so is an unknown rule in `disabledRules`. Otherwise nobody would notice a typo, and a misspelled `exclude` would protect nothing. Only `devsweep rules` goes on with an unknown rule, so that you can look up the right id.

A folder in `exclude` that isn't there is no error, because its disk may not be connected. But `scan` and `clean` name it, so that you notice a typo.

A rule in `disabledRules` is still cleaned when you name it, as in `devsweep clean maven-local`.

## Library

```swift
import DevSweepKit

let sweeper = SweepEngine()   // built-in rules, the real disk, real commands

// Progress and findings as they arrive, e.g. to drive a SwiftUI view model.
for try await event in sweeper.scan(ScanOptions()) {
    switch event {
    case .started(let ruleCount, let projectCount):
        print("Measuring \(ruleCount) rules across \(projectCount) project folders")
    case .ruleFinished(let rule, let findings):
        print(rule.title, findings.count)
    case .ruleFailed(let issue):
        print("Skipped \(issue.rule.id): \(issue.reason)")
    case .finished(let report):
        print("Done: \(report.findings.count) findings")
    }
}

// Or only the final report.
let report = try await sweeper.report(for: ScanOptions(olderThanDays: 14))

// The consumer decides what to clean.
let picked = report.findings.filter { $0.rule.safety == .safe && $0.rule.strategy != .reportOnly }
// It cleans only where a scan with these options may look.
let result = try await sweeper.cleanResult(for: picked, mode: .trash, within: report.options)
print("Moved \(result.freedBytes) bytes to the Trash")
```

`ScanReport`, `Finding` and `CleanResult` are `Codable` and `Hashable`, so you can save reports, compare them over time or send them as JSON.

`report.unreadFolders` has the folders that the scan had to read and couldn't, each with its reason: `noPermission`, `notFound` for a project folder that isn't there, or `link` for a project folder that is a link, and for a fixed place that is one or is behind one. Show them, because otherwise it looks as if there were nothing to clean. Three things aren't in the list: a fixed place that isn't there, which only means that you don't use that tool; a link inside a project folder; and a locked folder deep inside something that was measured, so that its size is too small.

A `Finding` lists the exact items cleaning would touch. To clean only some of them, pass a copy with fewer `items`. Before deleting, the engine checks every item against what its rule finds right now, so an old or edited report can't remove anything else.

`clean` also needs `ScanOptions`, and they are its limit: it leaves alone what isn't found by their rules, isn't in their project folders, or is in one of their excluded folders. Links are followed before paths are compared, so a link can't lead outside. What it refuses is in `failures`, each with the reason, and the rest is cleaned. Report-only findings are skipped, and aren't listed there. An app that lets people choose folders passes the ones chosen at that moment.

To use it in an app, add `https://github.com/rexcosta/dev-sweep` in Xcode (File ▸ Add Package Dependencies…) and link `DevSweepKit`. From another package: `.package(url: "https://github.com/rexcosta/dev-sweep", from: "1.0.0")` and `.product(name: "DevSweepKit", package: "dev-sweep")`.

### How it fits together

| Protocol | What it is | Built in |
|---|---|---|
| `CleanupRule` | One kind of junk: `info` (id, title, ecosystem, safety, strategy, note, and a `commandLineNote` that only `devsweep` prints) and `locate` | |
| `PathRule` | Junk at fixed places, `~` and `*` allowed | `FixedPathsRule` |
| `ProjectRule` | A folder next to a marker file in your projects | `ProjectFolderRule` |
| `RuleProvider` | Where rules come from | `BuiltInRules`, `XcodeRules`, `DockerRules`…, `JSONRuleProvider` |
| `FileSystemReading` | Read-only disk access | `LocalFileSystem` |
| `ItemRemoving` | The only thing that removes anything | `PermanentRemover`, `TrashRemover`, `DryRunRemover` |
| `CommandRunning` | Runs `docker` and `xcrun` | `ProcessRunner` |
| `Sweeper` | The engine | `SweepEngine` |

Storage a tool owns (Docker, simulators for removed iOS versions) implements `locate` itself, returns `.tool(reclaimableBytes:)` and cleans with a `.run(command:)` strategy.

### Adding a rule

```swift
struct FastlaneOutput: ProjectRule {
    let info = RuleInfo(id: "fastlane-output", title: "fastlane test output",
                        ecosystem: .custom, safety: .safe, strategy: .delete)
    let folder = "fastlane/test_output"
    let markers = ["fastlane/Fastfile"]
}

struct MyRules: RuleProvider {
    func rules() -> [any CleanupRule] { [FastlaneOutput()] }
}

let sweeper = SweepEngine(providers: [BuiltInRules(), MyRules()])
```

Or add it to the per-ecosystem files in `Sources/DevSweepKit/Catalog`.

## Safety

- **safe**: rebuilt automatically at little cost (build folders, DerivedData, logs).
- **caution**: rebuilt automatically, but costs a big download or a slow build (Gradle caches, node_modules, Docker images).
- **review**: may hold something you can't get back (archives with dSYMs, emulators, stopped Docker containers, Postgres data). The CLI only cleans these when you name the rule.

And underneath:

- Scans can't delete anything: rules only get read access to the disk.
- Nothing is removed unless the consumer passes it to `clean`. The CLI shows the list and asks first.
- Before removing, every item is checked again against what its rule finds right now, and against the limit that the consumer passes: rules, project folders and excluded folders.
- A guard refuses `~`, `~/Library`, `~/.gradle` and similar top-level folders, system folders, and anything inside `.git`, `.ssh` or `.gnupg`.
- Symlinks are never followed, except on the way to a project folder or to your home folder, and at the top of the disk, where macOS itself links `/tmp` and `/var`. When a place to look in is itself a link, such as `~/.gradle` after you moved it to another disk, the scan says so.
- Rails and Postgres logs are emptied in place, so running servers keep writing. `.keep`, `.gitkeep` and `.gitignore` files stay when a folder is emptied.
- Docker and simulators for removed iOS versions are only cleaned through their own commands. If Docker works with another machine, because of its context or `DOCKER_HOST`, nothing is measured or cleaned there, and the scan says so.
- Report-only rules (Postgres data, emulators, Ruby and Node versions, Docker volumes) are never cleaned. They show the size and say which tool to use.

## What it watches

### Xcode & iOS

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `xcode-derived-data` | safe | `~/Library/Developer/Xcode/DerivedData` | empties it |
| `xcode-previews` | safe | `~/Library/Developer/Xcode/UserData/Previews`, `~/Library/Developer/Xcode/UserData/IB Support` | empties it |
| `xcode-caches` | safe | `~/Library/Caches/com.apple.dt.Xcode` | empties it |
| `simulator-caches` | safe | `~/Library/Developer/CoreSimulator/Caches` | empties it |
| `simulator-logs` | safe | `~/Library/Logs/CoreSimulator` | empties it |
| `xctest-devices` | safe | `~/Library/Developer/XCTestDevices` | empties it |
| `swift-build` | safe | `.build/` next to `Package.swift` | deletes it |
| `xcode-device-support` | caution | `~/Library/Developer/Xcode/* DeviceSupport` | empties it |
| `swiftpm-cache` | caution | `~/Library/Caches/org.swift.swiftpm` | empties it |
| `cocoapods-cache` | caution | `~/Library/Caches/CocoaPods` | empties it |
| `pods` | caution | `Pods/` next to `Podfile` | deletes it |
| `xcode-archives` | review | `~/Library/Developer/Xcode/Archives` | empties it |
| `simulator-devices` | review | `~/Library/Developer/CoreSimulator/Devices` | report only |
| `simulator-runtimes` | review | `/Library/Developer/CoreSimulator/Images`, `/Library/Developer/CoreSimulator/Cryptex/Images`, `/System/Library/AssetsV2/com_apple_MobileAsset_*SimulatorRuntime` | report only |
| `simulators-unavailable` | safe | `xcrun simctl list devices` | runs `xcrun simctl delete unavailable` |

### Android & Gradle

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `gradle-build` | safe | `build/` next to `build.gradle.kts` or `build.gradle` | deletes it |
| `gradle-project-cache` | safe | `.gradle/` next to `settings.gradle.kts` or `settings.gradle` | deletes it |
| `android-cxx` | safe | `.cxx/` next to `build.gradle.kts` or `build.gradle` | deletes it |
| `gradle-daemon-logs` | safe | `~/.gradle/daemon/*` | deletes `*.log` inside |
| `android-cache` | safe | `~/.android/cache` | empties it |
| `gradle-caches` | caution | `~/.gradle/caches` | empties it |
| `gradle-wrapper-dists` | caution | `~/.gradle/wrapper/dists` | empties it |
| `maven-local` | caution | `~/.m2/repository` | empties it |
| `android-avds` | review | `~/.android/avd/*.avd` | report only |
| `android-system-images` | review | `~/Library/Android/sdk/system-images/*/*` | report only |
| `android-ndk` | review | `~/Library/Android/sdk/ndk/*` | report only |

### Kotlin Multiplatform

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `kotlin-project-cache` | safe | `.kotlin/` next to `settings.gradle.kts` or `settings.gradle` | deletes it |
| `konan-toolchains` | caution | `~/.konan/kotlin-native-prebuilt-*` | deletes it |
| `konan-dependencies` | caution | `~/.konan/dependencies` | empties it |

### Docker

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `docker-build-cache` | caution | `docker system df` (Build Cache) | runs `docker builder prune --all --force` |
| `docker-containers` | review | `docker system df` (Containers) | runs `docker container prune --force` |
| `docker-images` | caution | `docker system df` (Images) | runs `docker image prune --all --force` |
| `docker-volumes` | review | `docker system df` (Local Volumes) | report only |

### Ruby & Rails

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `rails-logs` | safe | `log/` next to `config/application.rb` | empties `*.log` in place |
| `rails-tmp-cache` | safe | `tmp/cache/` next to `config/application.rb` | empties it |
| `bundler-vendor` | caution | `vendor/bundle/` next to `Gemfile` | deletes it |
| `ruby-versions` | review | `~/.rbenv/versions/*`, `~/.rubies/*`, `~/.rvm/rubies/*`, `~/.asdf/installs/ruby/*`, `~/.local/share/mise/installs/ruby/*` | report only |

### Postgres

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `postgres-logs` | safe | `/opt/homebrew/var/log`, `/usr/local/var/log`, `/opt/homebrew/var/postgres*/log`, `/usr/local/var/postgres*/log`, `~/Library/Application Support/Postgres/var-*`, `~/Library/Application Support/Postgres/var-*/log` | empties `postgres*.log` in place |
| `postgres-data` | review | `/opt/homebrew/var/postgres*`, `/usr/local/var/postgres*`, `~/Library/Application Support/Postgres/var-*` | report only |

### Node

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `node-modules` | caution | `node_modules/` next to `package.json` | deletes it |
| `npm-cache` | caution | `~/.npm/_cacache` | deletes it |
| `yarn-cache` | caution | `~/Library/Caches/Yarn` | empties it |
| `node-versions` | review | `~/.nvm/versions/node/*`, `~/.local/share/mise/installs/node/*`, `~/.asdf/installs/nodejs/*`, `~/.volta/tools/image/node/*` | report only |

### Android Studio & JetBrains

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `ide-logs` | safe | `~/Library/Logs/Google/AndroidStudio*`, `~/Library/Logs/JetBrains/*` | deletes it |
| `ide-caches` | caution | `~/Library/Caches/Google/AndroidStudio*`, `~/Library/Caches/JetBrains/*` | deletes it |

### Homebrew

| Rule | Safety | Where | Cleaning |
|---|---|---|---|
| `homebrew-cache` | safe | `~/Library/Caches/Homebrew` | empties it |

## Tests

```sh
swift test
```

The tests run against a fake home folder in a temporary directory, with fake `docker` answers. They never read or touch your real files.

If `swift test` can't find `XCTest`, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of it.
