# Contributing to DevSweep

## What you need

- Xcode 16 or later. The package itself needs only Swift 5.9, but the pinned version of swift-argument-parser needs Swift 6.

## Build and test

Open `Package.swift` in Xcode, choose the `DevSweep-Package` scheme and press ⌘U to run all the tests.

From Terminal:

```sh
swift build --build-tests
swift test
```

If the tests don't compile with the Command Line Tools, use Xcode's toolchain: put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of the command.

The tests don't look at your real files, and they don't need Docker or the network. They use a made-up home folder in a temporary folder, and made-up answers from `docker` and `xcrun`.

## Try a change

`swift run devsweep` scans your Mac and changes nothing.

**`swift run devsweep clean` deletes real files**, after it shows the list and asks. To see only what it would do, add `--dry-run`.

## Code

`CLAUDE.md` describes the architecture and the rules of the code. If a change alters public behavior, update `README.md` in the same pull request. The README lists every built-in rule, so a new or changed rule needs its row there too.

## Branches and pull requests

- `main` accepts changes only through a pull request. Nobody pushes to it.
- Start each change on a new branch from the latest `main`. Give the branch a short name that says what it changes, such as `devsweepkit`.
- Open a pull request. The template asks for a summary, the changes, a test plan and notes.
- A change that needs another change that is not merged yet can start from that change's branch. Set the base of its pull request to that branch. Merge such a stack in order, from the bottom, with **Create a merge commit**. A squash or a rebase merge makes new commits, and the next pull request of the stack does not have them.
- After the merge, delete the branch.

## Commits

- Write the subject as an instruction, such as "Add the DevSweepKit library", in 72 characters or fewer.
- The repository is public, so each commit shows its email address. To keep your own address private, use the noreply address that GitHub gives you: turn on **Keep my email addresses private** in the email settings of your GitHub account, and set that address with `git config user.email`. With that setting, merges in the browser use it too.

## Editor settings

`.editorconfig` gives the style of the files: 4 spaces in Swift, 2 in JSON, and a newline at the end of each file. Xcode 16 and later follow it.

## Working notes

Git ignores `docs/superpowers`. Designs and plans that you write while you work can stay there, on your Mac.
