import Foundation

/// Docker's build cache, containers, images and volumes. Docker keeps everything in its own
/// disk image, so sizes come from `docker system df` and cleaning goes through `docker … prune`.
/// Only Docker on this machine counts: `docker` can also work with a server.
public struct DockerRules: RuleProvider {
    public init() {}

    public func rules() -> [any CleanupRule] {
        let usage = DockerSystemDF()  // Shared, so `docker system df` runs once per scan.
        return [
            DockerStorageRule(
                info: RuleInfo(
                    id: "docker-build-cache", title: "Docker build cache", ecosystem: .docker, safety: .caution,
                    strategy: .run(command: ["docker", "builder", "prune", "--all", "--force"]),
                    note: "Layers cached by `docker build`. The next builds start from scratch."
                ),
                row: "Build Cache", usage: usage
            ),
            DockerStorageRule(
                info: RuleInfo(
                    id: "docker-containers", title: "Stopped Docker containers", ecosystem: .docker, safety: .review,
                    strategy: .run(command: ["docker", "container", "prune", "--force"]),
                    note: "What a container saved outside a volume is gone for good."
                ),
                row: "Containers", usage: usage
            ),
            DockerStorageRule(
                info: RuleInfo(
                    id: "docker-images", title: "Unused Docker images", ecosystem: .docker, safety: .caution,
                    strategy: .run(command: ["docker", "image", "prune", "--all", "--force"]),
                    note: "Images no container uses. Pulled again when you need them."
                ),
                row: "Images", usage: usage
            ),
            DockerStorageRule(
                info: RuleInfo(
                    id: "docker-volumes", title: "Unused Docker volumes", ecosystem: .docker, safety: .review,
                    strategy: .reportOnly,
                    note: "Volumes can hold databases, Postgres data included. Check `docker volume ls --filter dangling=true` before `docker volume prune`."
                ),
                row: "Local Volumes", usage: usage
            ),
        ]
    }
}

/// One row of `docker system df`.
struct DockerStorageRule: CleanupRule {
    let info: RuleInfo
    /// "Images", "Containers", "Local Volumes" or "Build Cache".
    let row: String
    let usage: DockerSystemDF

    func locate(in context: ScanContext) async throws -> RuleMatch {
        let bytes = try await usage.reclaimable(row, commands: context.commands)
        return .tool(reclaimableBytes: bytes)
    }
}

/// Runs `docker system df` once and shares the answer between the Docker rules.
actor DockerSystemDF {
    private var pending: Task<[String: Int64]?, any Error>?

    /// Reclaimable bytes for a row, or nil if Docker isn't installed. Throws if it's installed
    /// but doesn't answer, e.g. because Docker Desktop isn't running, or if it works with another machine.
    func reclaimable(_ row: String, commands: any CommandRunning) async throws -> Int64? {
        if pending == nil {
            pending = Task { try await DockerSystemDF.fetch(commands) }
        }
        guard let task = pending, let rows = try await task.value else { return nil }
        return rows[row] ?? 0
    }

    static func fetch(_ commands: any CommandRunning) async throws -> [String: Int64]? {
        // Docker itself says where its commands go, because that depends on its context and on DOCKER_HOST.
        // It doesn't have to run for that.
        let endpoint = try await commands.run(
            ["docker", "context", "inspect", "--format", "{{.Endpoints.docker.Host}}"], timeout: .seconds(30)
        )
        if endpoint.status == 127 { return nil }  // `env` couldn't find docker.
        try check(endpoint)
        let host = endpoint.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.hasPrefix("unix://") else {
            throw SweepError.toolUnavailable("Docker works with another machine: \(host)")
        }

        let result = try await commands.run(["docker", "system", "df", "--format", "{{json .}}"], timeout: .seconds(120))
        try check(result)
        var rows: [String: Int64] = [:]
        for line in result.output.split(separator: "\n") {
            guard let row = try? JSONDecoder().decode(Row.self, from: Data(line.utf8)) else { continue }
            rows[row.type] = parseSize(row.reclaimable)
        }
        return rows
    }

    private static func check(_ result: CommandOutput) throws {
        guard result.status != 0 else { return }
        let firstLine = result.output.split(separator: "\n").first.map { String($0) } ?? "exit status \(result.status)"
        throw SweepError.toolUnavailable("Docker didn't answer: \(firstLine)")
    }

    private struct Row: Decodable {
        let type: String
        let reclaimable: String

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case reclaimable = "Reclaimable"
        }
    }

    /// Docker's sizes, e.g. "1.2GB (45%)" → 1_200_000_000. Docker uses decimal units.
    static func parseSize(_ text: String) -> Int64 {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let number = String(trimmed.prefix { $0.isNumber || $0 == "." })
        guard let value = Double(number) else { return 0 }
        let unit = trimmed.dropFirst(number.count).trimmingCharacters(in: .whitespaces).uppercased()
        let factors: [(suffix: String, factor: Double)] = [
            ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("KB", 1e3), ("B", 1),
        ]
        let factor = factors.first { unit.hasPrefix($0.suffix) }?.factor ?? 1
        return Int64((value * factor).rounded())
    }
}
