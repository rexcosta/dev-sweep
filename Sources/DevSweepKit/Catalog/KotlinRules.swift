import Foundation

/// Kotlin Multiplatform and Kotlin/Native.
public struct KotlinRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            ProjectFolderRule(
                RuleInfo(
                    id: "kotlin-project-cache", title: "Project .kotlin folders", ecosystem: .kotlin, safety: .safe,
                    strategy: .delete,
                    note: "Per-project Kotlin data (Kotlin 2.0 and later), recreated on the next build."
                ),
                folder: ".kotlin", markers: ["settings.gradle.kts", "settings.gradle"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "konan-toolchains", title: "Kotlin/Native compilers", ecosystem: .kotlin, safety: .caution,
                    strategy: .delete,
                    note: "One per Kotlin version you've built with, downloaded again when needed. Each folder is named after its Kotlin version.",
                    commandLineNote: "--older-than goes by file dates, not last use, so it can include versions you still use."
                ),
                paths: ["~/.konan/kotlin-native-prebuilt-*"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "konan-dependencies", title: "Kotlin/Native dependencies", ecosystem: .kotlin, safety: .caution,
                    strategy: .deleteContents(),
                    note: "LLVM and platform libraries, downloaded again by the next iOS build.",
                    commandLineNote: "--older-than goes by file dates, not last use, so it can include ones you still use."
                ),
                paths: ["~/.konan/dependencies"]
            ),
        ]
    }
}
