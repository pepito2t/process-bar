import Foundation

/// Claude Code runs its sub-agents inside the session's own process, so `ps` never sees them.
/// It does keep a `.meta.json` per sub-agent next to the session's transcript, marked `finished` once done.
struct Subagent: Identifiable, Sendable, Decodable, Equatable {
    var id = ""
    let description: String
    let model: String?
    let spawnDepth: Int?
    let finished: Bool?

    enum CodingKeys: String, CodingKey { case description, model, spawnDepth, finished }
}

/// What Claude Code writes about each running session; `status` is `busy`, `shell` or `idle`.
struct ClaudeSession: Decodable {
    let sessionId: String
    let status: String?
}

enum ClaudeSubagents {
    /// A sub-agent killed with its session never gets `finished`; a silent transcript gives it away.
    static let staleAfter: TimeInterval = 600
    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")

    static func session(of pid: Int32, claudeHome: URL = home) -> ClaudeSession? {
        guard let data = FileManager.default.contents(atPath: claudeHome.appendingPathComponent("sessions/\(pid).json").path) else { return nil }
        // A file caught mid-write fails to decode; the next scan two seconds later reads it whole.
        return try? JSONDecoder().decode(ClaudeSession.self, from: data)
    }

    static func running(in session: ClaudeSession, claudeHome: URL = home, now: Date = Date()) -> [Subagent] {
        guard let folder = subagentsFolder(of: session.sessionId, claudeHome: claudeHome),
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return files.filter { $0.hasSuffix(".meta.json") }.compactMap { file -> Subagent? in
            let meta = folder.appendingPathComponent(file)
            let transcript = folder.appendingPathComponent(file.replacingOccurrences(of: ".meta.json", with: ".jsonl"))
            guard let data = FileManager.default.contents(atPath: meta.path),
                  var subagent = try? JSONDecoder().decode(Subagent.self, from: data), subagent.finished != true,
                  let written = (try? transcript.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(written) < staleAfter
            else { return nil }
            subagent.id = file
            return subagent
        }
        .sorted { ($0.spawnDepth ?? 1, $0.description) < ($1.spawnDepth ?? 1, $1.description) }
    }

    /// Transcripts sit under a folder named after the project path, which can have moved since; the session id can't.
    private static func subagentsFolder(of sessionId: String, claudeHome: URL) -> URL? {
        let projects = claudeHome.appendingPathComponent("projects")
        let candidates = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        return candidates.lazy
            .map { projects.appendingPathComponent($0).appendingPathComponent(sessionId).appendingPathComponent("subagents") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
