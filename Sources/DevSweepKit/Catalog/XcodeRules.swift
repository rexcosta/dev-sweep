import Foundation

/// Xcode, simulators, SwiftPM and CocoaPods.
public struct XcodeRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        [
            FixedPathsRule(
                RuleInfo(
                    id: "xcode-derived-data", title: "Xcode DerivedData", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents(),
                    note: "Build products and indexes, one folder per project. Xcode rebuilds them.",
                    commandLineNote: "--older-than 14 keeps the projects you're working on."
                ),
                paths: ["~/Library/Developer/Xcode/DerivedData"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "xcode-previews", title: "SwiftUI previews and IB simulators", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents(),
                    note: "Simulator data for previews and Interface Builder, recreated on demand. Newer Xcode versions may protect some of it; anything that can't be removed is reported."
                ),
                paths: ["~/Library/Developer/Xcode/UserData/Previews", "~/Library/Developer/Xcode/UserData/IB Support"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "xcode-caches", title: "Xcode caches", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents()
                ),
                paths: ["~/Library/Caches/com.apple.dt.Xcode"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "simulator-caches", title: "Simulator caches", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents(),
                    note: "Rebuilt the next time a simulator boots."
                ),
                paths: ["~/Library/Developer/CoreSimulator/Caches"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "simulator-logs", title: "Simulator logs", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents()
                ),
                paths: ["~/Library/Logs/CoreSimulator"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "xctest-devices", title: "Simulator clones from parallel testing", ecosystem: .xcode, safety: .safe,
                    strategy: .deleteContents()
                ),
                paths: ["~/Library/Developer/XCTestDevices"]
            ),
            UnavailableSimulatorsRule(),
            ProjectFolderRule(
                RuleInfo(
                    id: "swift-build", title: "SwiftPM .build folders", ecosystem: .xcode, safety: .safe,
                    strategy: .delete,
                    note: "Build output of Swift packages, recreated on the next build."
                ),
                folder: ".build", markers: ["Package.swift"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "xcode-device-support", title: "Device support files", ecosystem: .xcode, safety: .caution,
                    strategy: .deleteContents(),
                    note: "Debug symbols for every OS version of every device you've plugged in. Copied again the next time you connect that device, which takes a few minutes."
                ),
                paths: ["~/Library/Developer/Xcode/* DeviceSupport"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "swiftpm-cache", title: "SwiftPM package cache", ecosystem: .xcode, safety: .caution,
                    strategy: .deleteContents(),
                    note: "Downloaded package repositories, fetched again on the next resolve."
                ),
                paths: ["~/Library/Caches/org.swift.swiftpm"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "cocoapods-cache", title: "CocoaPods cache", ecosystem: .xcode, safety: .caution,
                    strategy: .deleteContents()
                ),
                paths: ["~/Library/Caches/CocoaPods"]
            ),
            ProjectFolderRule(
                RuleInfo(
                    id: "pods", title: "Pods folders", ecosystem: .xcode, safety: .caution,
                    strategy: .delete,
                    note: "Restore with `pod install`."
                ),
                folder: "Pods", markers: ["Podfile"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "xcode-archives", title: "Xcode archives", ecosystem: .xcode, safety: .review,
                    strategy: .deleteContents(),
                    note: "They hold the dSYMs of builds you shipped. Keep the ones you may need to symbolicate crashes, and delete the others in Xcode ▸ Window ▸ Organizer.",
                    commandLineNote: "Or clean with --older-than 365."
                ),
                paths: ["~/Library/Developer/Xcode/Archives"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "simulator-devices", title: "All simulators", ecosystem: .xcode, safety: .review,
                    strategy: .reportOnly,
                    note: "Delete simulators you don't use in Xcode ▸ Window ▸ Devices and Simulators, or reset them all with `xcrun simctl erase all`."
                ),
                paths: ["~/Library/Developer/CoreSimulator/Devices"]
            ),
            FixedPathsRule(
                RuleInfo(
                    id: "simulator-runtimes", title: "Simulator runtimes", ecosystem: .xcode, safety: .review,
                    strategy: .reportOnly,
                    note: "Remove iOS versions you no longer test on in Xcode ▸ Settings ▸ Components, or with `xcrun simctl runtime delete`."
                ),
                paths: [
                    "/Library/Developer/CoreSimulator/Images", "/Library/Developer/CoreSimulator/Cryptex/Images",
                    "/System/Library/AssetsV2/com_apple_MobileAsset_*SimulatorRuntime",
                ]
            ),
        ]
    }
}

/// Simulators whose iOS runtime is no longer installed. Measured from `simctl list`,
/// removed with `simctl delete unavailable`.
struct UnavailableSimulatorsRule: CleanupRule {
    let info = RuleInfo(
        id: "simulators-unavailable", title: "Simulators for removed iOS versions", ecosystem: .xcode, safety: .safe,
        strategy: .run(command: ["xcrun", "simctl", "delete", "unavailable"]),
        note: "Simulators whose runtime is no longer installed. They can't boot anyway."
    )

    func locate(in context: ScanContext) async throws -> RuleMatch {
        let result = try await context.commands.run(["xcrun", "simctl", "list", "devices", "--json"], timeout: .seconds(120))
        guard result.status == 0 else { return .tool(reclaimableBytes: nil) }  // No Xcode on this Mac.

        let list = try JSONDecoder().decode(DeviceList.self, from: Data(result.output.utf8))
        let devicesFolder = context.fileSystem.homeDirectory
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        var bytes: Int64 = 0
        for device in list.devices.values.joined() where device.isAvailable == false {
            if let usage = try? await context.fileSystem.usage(of: devicesFolder.appendingPathComponent(device.udid)) {
                bytes += usage.bytes
            }
        }
        return .tool(reclaimableBytes: bytes)
    }

    private struct DeviceList: Decodable {
        let devices: [String: [Device]]

        struct Device: Decodable {
            let udid: String
            let isAvailable: Bool?
        }
    }
}
