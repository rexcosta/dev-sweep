import Foundation

/// Gradle, the Android SDK and emulators.
public struct AndroidRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            ProjectFolderRule(
                RuleInfo(
                    id: "gradle-build", title: "Gradle build folders", ecosystem: .android, safety: .safe,
                    strategy: .delete,
                    note: "Build output of each module, recreated on the next build."
                ),
                folder: "build", markers: ["build.gradle.kts", "build.gradle"]
            ),
            ProjectFolderRule(
                RuleInfo(
                    id: "gradle-project-cache", title: "Project .gradle folders", ecosystem: .android, safety: .safe,
                    strategy: .delete
                ),
                folder: ".gradle", markers: ["settings.gradle.kts", "settings.gradle"]
            ),
            ProjectFolderRule(
                RuleInfo(
                    id: "android-cxx", title: "NDK .cxx folders", ecosystem: .android, safety: .safe,
                    strategy: .delete
                ),
                folder: ".cxx", markers: ["build.gradle.kts", "build.gradle"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "gradle-daemon-logs", title: "Gradle daemon logs", ecosystem: .android, safety: .safe,
                    strategy: .deleteContents(matching: "*.log")
                ),
                paths: ["~/.gradle/daemon/*"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "android-cache", title: "Android SDK download cache", ecosystem: .android, safety: .safe,
                    strategy: .deleteContents()
                ),
                paths: ["~/.android/cache"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "gradle-caches", title: "Gradle caches", ecosystem: .android, safety: .caution,
                    strategy: .deleteContents(),
                    note: "Dependencies and build cache, downloaded again on the next build. Stop the daemons first: ./gradlew --stop"
                ),
                paths: ["~/.gradle/caches"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "gradle-wrapper-dists", title: "Gradle versions", ecosystem: .android, safety: .caution,
                    strategy: .deleteContents(),
                    note: "One per Gradle version any project ever used, downloaded again when needed. Each project's gradle-wrapper.properties names the one it needs.",
                    commandLineNote: "--older-than goes by file dates, not last use, so it can include versions you still use."
                ),
                paths: ["~/.gradle/wrapper/dists"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "maven-local", title: "Maven local repository", ecosystem: .android, safety: .caution,
                    strategy: .deleteContents(),
                    note: "Downloaded again on demand, but anything you published with publishToMavenLocal has to be published again."
                ),
                paths: ["~/.m2/repository"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "android-avds", title: "Android emulators", ecosystem: .android, safety: .review,
                    strategy: .reportOnly,
                    note: "Each emulator keeps its own disk image. Delete unused ones in Android Studio ▸ Device Manager."
                ),
                paths: ["~/.android/avd/*.avd"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "android-system-images", title: "Emulator system images", ecosystem: .android, safety: .review,
                    strategy: .reportOnly,
                    note: "Uninstall API levels you don't test on in Android Studio ▸ SDK Manager."
                ),
                paths: ["~/Library/Android/sdk/system-images/*/*"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "android-ndk", title: "NDK versions", ecosystem: .android, safety: .review,
                    strategy: .reportOnly,
                    note: "Keep the versions your projects pin with ndkVersion and uninstall the rest in SDK Manager."
                ),
                paths: ["~/Library/Android/sdk/ndk/*"]
            ),
        ]
    }
}
