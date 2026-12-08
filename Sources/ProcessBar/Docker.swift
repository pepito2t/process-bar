import Foundation

struct Container: Identifiable, Sendable, Decodable {
    let id: String
    let name: String
    let image: String
    let state: String
    let status: String
    let publishedPorts: String

    enum CodingKeys: String, CodingKey {
        case id = "ID", name = "Names", image = "Image", state = "State", status = "Status", publishedPorts = "Ports"
    }

    var isRunning: Bool { state == "running" }

    /// Host side of each mapping: `0.0.0.0:3025->3025/tcp, [::]:3025->3025/tcp, 8080/tcp` gives [3025].
    var ports: [Int] {
        Set(publishedPorts.split(separator: ",").compactMap { mapping -> Int? in
            guard let arrow = mapping.range(of: "->") else { return nil }
            return mapping[..<arrow.lowerBound].split(separator: ":").last.flatMap { Int($0) }
        }).sorted()
    }
}

enum Docker {
    enum DockerError: Error { case notInstalled }

    static let docker = executable("docker")
    static let colima = executable("colima")

    private static func executable(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// Fails when the engine is down, which is how a stopped colima shows: `colima status` costs ten times more.
    static func containers() throws -> [Container] {
        guard let docker else { throw DockerError.notInstalled }
        return try parse(ProcessScanner.run(docker, ["ps", "--all", "--format", "{{json .}}"]))
    }

    static func parse(_ output: String) throws -> [Container] {
        try output.split(separator: "\n").map { try JSONDecoder().decode(Container.self, from: Data($0.utf8)) }
    }

    /// `start`, `stop` or `restart` one container.
    static func perform(_ command: String, on container: Container) throws {
        guard let docker else { throw DockerError.notInstalled }
        _ = try ProcessScanner.run(docker, [command, container.id])
    }

    static func setColima(running: Bool) throws {
        guard let colima else { throw DockerError.notInstalled }
        _ = try ProcessScanner.run(colima, [running ? "start" : "stop"])
    }
}
