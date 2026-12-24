# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

Use Xcode's toolchain for every build and test. The Command Line Tools have no XCTest, so the test targets don't compile while `xcode-select` points there. That failure is not a code bug.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build --build-tests                                       # everything, tests included
swift test                                                      # all tests
swift test --filter PlanTests                                   # one suite
swift test --filter DevSweepKitTests/testDryRunChangesNothing   # one test
swift run devsweep                                              # scans this Mac, and changes nothing
```

Never run `devsweep clean` without `--dry-run`, unless the user asks for it: it deletes real files of this Mac.

## Architecture

A Swift package for macOS 13+, with swift-tools 5.9 and two products:

- **`DevSweepKit`**, the library: rules, engine and reports. It has no dependencies and prints nothing, so an app can use it.
- **`devsweep`**, the command-line tool on top of it. Only this target uses swift-argument-parser.

Rules say where junk is, the engine measures it, the consumer picks from the report, and only the engine deletes. `Sources/DevSweepKit/DevSweepProtocols.swift` has the protocols and the values that they pass on. Around it:

- `Catalog/`: the built-in rules, one provider per ecosystem, and `JSONRuleProvider` for the rules of a config file.
- `Rules/`: how `PathRule` and `ProjectRule` find their places, `Glob`, and the words that describe a rule.
- `Engine/`: `SweepEngine` and its parts.
- `IO/`: the real disk, commands and removers.

### Scanning

- `ProjectIndexer` walks the project folders once, for the markers of all project rules. It skips hidden folders, bundles, build output and dependencies, so it finds no project inside one.
- `RecordingFileSystem` is the disk of one scan. It remembers the folders that couldn't be read (`report.unreadFolders`), because for those "nothing found" would be a wrong answer. It never opens a folder that the scan didn't ask for: an app may have promised not to look there.
- A rule that throws becomes an issue in the report, and the scan goes on. A tool that isn't installed is no issue: its rule returns `.tool(reclaimableBytes: nil)`.
- Measuring, deleting and commands run in `Blocking.run`, off Swift's thread pool. `Limiter` lets at most `parallelism` measurements run at once.

### Cleaning

- `clean(_:mode:within:)` takes the picked findings and a limit, the `ScanOptions`. It keeps only what each rule finds again right now, and only where a scan with these options may look. The rest comes back in `failures`, each with its reason. Only report-only findings are left out without one.
- There is no way to clean without a limit, so that nobody can forget it. Don't add one.
- Paths are compared after links are followed, so a link can't lead outside the limit.
- A rule with a `.run` command asks its tool again before the command runs.
- `SafetyGuard` checks every path right before it is deleted or emptied, whatever the rule says.

### Adding a rule

- Add it to the provider of its ecosystem in `Catalog/`, as a `FixedPathsRule` or a `ProjectFolderRule`. Storage that a tool owns needs a type of its own, such as `DockerStorageRule`: it returns `.tool`, and a `.run` command cleans it.
- `safety` says what cleaning costs. `safe` is rebuilt at little cost, `caution` costs a download or a slow build, and `review` may hold something that nobody can get back. `.reportOnly` is for what only its own tool should delete, such as databases.
- `note` is shown in apps too, so it names no option of `devsweep`. Those go in `commandLineNote`.
- People type a rule's `id` and put it in their config file, so an `id` doesn't change.
- Add the rule to its table in `README.md`. No test compares the two.

### The command-line tool

`DevSweepCommand.swift` has the commands `scan`, `clean` and `rules` with their own options, `Options.swift` the options that they share and the config file, and `Output.swift` the reports, lists and warnings. `clean` lists every path and asks before it deletes. It runs `review` rules only when they are named.

## Rules

- Scans only read: a rule gets a `ScanContext`, which has no remover.
- Nothing that is a symlink, or is behind one, is found or followed. It could lead anywhere. Links above a project folder or the home folder are fine, and so is one at the top of the disk, where macOS itself links `/tmp` and `/var`.
- Never build a command from a string or run it through a shell: `CommandRunning` gets the arguments one by one.
- The package needs nothing of the apps that use it, and doesn't name them.
- Keep `README.md` in step with changes to public behavior.
- Doc comments and the README use short, plain sentences that say what a thing does and why. Write new ones the same way.

## Tests

XCTest, not Swift Testing. No test may look at real files of the Mac, run a real command or need the network.

- **The made-up Mac:** `makeFakeMachine()` makes a home folder in a temporary folder. `engine()` works on it with `FakeCommands`, where a command without an answer acts like a tool that isn't installed.
- **The rules in a test:** `scan(_:)` uses only the rules that stay in the home folder and the projects (`hermeticRuleIDs`), unless the test names its rules. A scan with every rule would look at real places, such as `/opt/homebrew/var`.
- **Other disks:** `FakeDisk` is for places outside the home folder. `lock(_:)` takes away the permissions of a folder until the test ends.
- **The tool:** `devsweepTests` checks what `devsweep` prints, what it takes from the config file and what `clean` picks.

## Docs

Designs and plans go in `docs/superpowers/`. They are local: `.gitignore` keeps that folder and `.superpowers/` out of the repository.

## PRs

- Do not use `git push` for the `main` branch. Make each change in a branch, and send the branch as a PR.
- Before you make a PR, use the `pr-description` agent. Tell the agent the branch, its base branch, and which checks you did.
- Show the title and the body from the agent to the user before you make the PR.
- Do not merge a PR. The user merges the PRs.
