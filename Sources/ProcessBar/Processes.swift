import Foundation

struct ProcessRow: Identifiable, Sendable {
    let pid: Int32
    let parentPid: Int32
    let ageSeconds: Int
    let cpuPercent: Double
    let memoryKB: Int
    let tty: String
    let user: String
    /// `ps` state letters: R running, S/I sleeping, U disk wait, T stopped, Z zombie.
    let state: String
    let command: String
    /// Real executable path (`proc_pidpath`); daemons often show a bare name in `command`.
    var executablePath = ""
    var workingDirectory = ""
    var ports: [Int] = []
    var descendants: [Int32] = []
    /// The agent whose shell started this command (`Claude Code`, `Codex`…), nil for a person's terminal.
    var launchedBy: String?

    var id: Int32 { pid }
    var tree: [Int32] { [pid] + descendants }

    /// The program that matters: `vite` for `node …/vite.js`, `pnpm dev` for `node …/pnpm dev`.
    var name: String {
        if let app = command.range(of: ".app/Contents/MacOS/") {
            return String(command[app.upperBound...]).components(separatedBy: " -").first ?? command
        }
        var words = command.split(separator: " ").map(String.init)[...]
        while let word = words.first, word.hasPrefix("-") || word.contains("=") || Self.interpreters.contains(Self.program(word)) {
            words.removeFirst()
        }
        guard let first = words.popFirst() else { return Self.program(firstWord) }
        let program = Self.program(first)
        guard Self.packageManagers.contains(program) else { return program }
        let task = words.filter { !$0.hasPrefix("-") }.prefix(2)
        let shown = ["run", "exec", "x", "dlx"].contains(task.first ?? "") ? task : task.prefix(1)
        return ([program] + shown).joined(separator: " ")
    }

    var title: String { Self.agentLabels[name] ?? name }

    /// Coding agents found by their binary; adding one is one entry, no other setting.
    static let agentLabels = ["claude": "Claude Code", "codex": "Codex", "opencode": "opencode"]
    static let interpreters: Set = ["node", "python", "python3", "ruby", "deno", "env"]
    static let packageManagers: Set = ["npm", "pnpm", "yarn", "npx", "bun", "bunx", "uv"]

    private static func program(_ path: String) -> String {
        let file = (path as NSString).lastPathComponent
        let scriptExtensions: Set = ["js", "mjs", "cjs", "ts", "py", "rb"]
        return scriptExtensions.contains((file as NSString).pathExtension) ? (file as NSString).deletingPathExtension : file
    }

    private var firstWord: String { command.split(separator: " ").first.map(String.init) ?? command }

    var isAgentSession: Bool { Self.agentLabels[name] != nil }
    var isDetached: Bool { tty == "??" || parentPid == 1 }

    var isShell: Bool {
        ["zsh", "bash", "fish", "sh"].contains(String((firstWord as NSString).lastPathComponent.drop { $0 == "-" }))
    }
    /// A shell a person types into; not the `sh -c` a script spawns.
    var isInteractiveShell: Bool { isShell && !command.split(separator: " ").contains("-c") }

    /// Where it runs and who started it.
    func summary(home: String = NSHomeDirectory()) -> String {
        var folder = workingDirectory
        for prefix in [home + "/Developer/", home + "/"] where folder.hasPrefix(prefix) {
            folder = String(folder.dropFirst(prefix.count))
            break
        }
        if folder == home { folder = "~" }
        if folder == "/" { folder = "" }
        let origin = isAgentSession
            ? (isDetached ? "detached" : "terminal \(tty)")
            : launchedBy.map { "started by \($0)" } ?? (tty == "??" ? "" : "terminal \(tty)")
        return [folder, origin].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var status: Status {
        if state.hasPrefix("T") || state.hasPrefix("Z") { return .stopped }
        return state.hasPrefix("R") || cpuPercent >= 1 ? .active : .waiting
    }

    enum Status { case active, waiting, stopped }
}

struct Scan: Sendable {
    var agents: [ProcessRow]
    var commands: [ProcessRow]
    var orphans: [ProcessRow]
    /// Something went wrong that left the lists usable.
    var problem: String?
}

enum ProcessScanner {
    /// Processes started by launchd that belong to the user but are not apps or system services:
    /// what is left behind when a terminal, a test run or an agent session dies without cleaning up.
    static let keptPatterns = [
        "/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/", "/CoreServices/", ".appex/",
        "limactl", "ssh: ",
    ]
    static let leftoverAppPatterns = ["ms-playwright", "Chrome for Testing"]

    /// `launchdJobs`: PIDs of the user's launchd agents (brew services, ssh-agent…), which have launchd as parent on purpose.
    static func isOrphan(_ row: ProcessRow, user: String, launchdJobs: Set<Int32>) -> Bool {
        guard row.parentPid == 1, row.user == user, !row.isAgentSession, !launchdJobs.contains(row.pid) else { return false }
        let identity = row.executablePath + " " + row.command
        if leftoverAppPatterns.contains(where: identity.contains) { return true }
        if identity.contains(".app/Contents/") { return false }
        return !keptPatterns.contains(where: identity.contains)
    }

    /// What a person typed in a terminal, or an agent ran through its shell tool: a dev server, an `ssh`, an editor…
    static func isCommand(_ row: ProcessRow, parent: ProcessRow?, grandparent: ProcessRow?, user: String) -> Bool {
        guard row.user == user, !row.isShell, !row.isAgentSession, let parent else { return false }
        return parent.isInteractiveShell || (parent.isShell && grandparent?.isAgentSession == true)
    }

    /// One pass over the machine: what the panel and the menu bar icon show.
    static func scan(user: String) -> Result<Scan, any Error> {
        let rows: [ProcessRow]
        let launchdJobs: Set<Int32>
        do {
            rows = try snapshot()
            launchdJobs = try launchdJobPids()
        } catch {
            return .failure(error)
        }
        // Ports only decorate the rows: without them the lists are still right.
        var problem: String?
        let listening: [Int32: Set<Int>]
        do {
            listening = try listeningPorts(user: user)
        } catch {
            listening = [:]
            problem = "Ports unavailable: \(error)"
        }
        let byPid = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let children = Dictionary(grouping: rows, by: \.parentPid)
        let parent = { (row: ProcessRow) in byPid[row.parentPid] }
        let described = { (row: ProcessRow) -> ProcessRow in
            var row = row
            row.workingDirectory = workingDirectory(of: row.pid)
            row.descendants = descendants(of: row.pid, children: children)
            row.ports = Set(row.tree.flatMap { listening[$0] ?? [] }).sorted()
            if let shell = parent(row), shell.isShell, let agent = parent(shell), agent.isAgentSession { row.launchedBy = agent.title }
            return row
        }
        let oldestFirst = { (rows: [ProcessRow]) in rows.map(described).sorted { $0.ageSeconds > $1.ageSeconds } }
        return .success(Scan(
            agents: oldestFirst(rows.filter(\.isAgentSession)),
            // A quick `ls`, `grep` or build step would flicker in and out at every scan.
            commands: oldestFirst(rows.filter {
                $0.ageSeconds >= 10 && isCommand($0, parent: parent($0), grandparent: parent($0).flatMap(parent), user: user)
            }),
            orphans: oldestFirst(rows.filter { isOrphan($0, user: user, launchdJobs: launchdJobs) }),
            problem: problem
        ))
    }

    /// Everything a process started, at any depth: `pnpm dev` itself listens on nothing, its `vite` child does.
    static func descendants(of pid: Int32, children: [Int32: [ProcessRow]]) -> [Int32] {
        var found: [Int32] = []
        var pending = children[pid] ?? []
        while let child = pending.popLast() {
            found.append(child.pid)
            pending += children[child.pid] ?? []
        }
        return found
    }

    /// `lsof` exits with 1 when nothing listens.
    static func listeningPorts(user: String) throws -> [Int32: Set<Int>] {
        parsePorts(try run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-u", user, "-Fpn"], okStatuses: [0, 1]))
    }

    /// `lsof -F pn` output: a `p<pid>` line, then one `n<address>:<port>` line per socket.
    static func parsePorts(_ output: String) -> [Int32: Set<Int>] {
        var ports: [Int32: Set<Int>] = [:]
        var pid: Int32?
        for line in output.split(separator: "\n") {
            if line.hasPrefix("p") {
                pid = Int32(line.dropFirst())
            } else if line.hasPrefix("n"), let pid, let port = line.split(separator: ":").last.flatMap({ Int($0) }) {
                ports[pid, default: []].insert(port)
            }
        }
        return ports
    }

    static func snapshot() throws -> [ProcessRow] {
        let output = try run("/bin/ps", ["-axww", "-o", "pid=,ppid=,etime=,%cpu=,rss=,tty=,user=,state=,command="])
        return output.split(separator: "\n").compactMap { line in
            guard var row = parse(String(line)) else { return nil }
            if row.parentPid == 1 { row.executablePath = executablePath(of: row.pid) }
            return row
        }
    }

    static func launchdJobPids() throws -> Set<Int32> {
        Set(try run("/bin/launchctl", ["list"]).split(separator: "\n").compactMap { line in
            line.split(separator: "\t").first.flatMap { Int32($0) }
        })
    }

    private static func run(_ tool: String, _ arguments: [String], okStatuses: Set<Int32> = [0]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard okStatuses.contains(process.terminationStatus) else { throw ScanError.toolFailed(tool, process.terminationStatus) }
        return String(decoding: data, as: UTF8.self)
    }

    static func executablePath(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    static func workingDirectory(of pid: Int32) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func parse(_ line: String) -> ProcessRow? {
        let fields = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true).map(String.init)
        guard fields.count == 9, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
              let age = seconds(fromElapsed: fields[2]), let cpu = Double(fields[3]), let rss = Int(fields[4])
        else { return nil }
        return ProcessRow(pid: pid, parentPid: parent, ageSeconds: age, cpuPercent: cpu, memoryKB: rss,
                          tty: fields[5], user: fields[6], state: fields[7], command: fields[8])
    }

    /// `ps` elapsed time: [[dd-]hh:]mm:ss
    static func seconds(fromElapsed text: String) -> Int? {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Int(dayParts[0]) : 0
        let clock = dayParts.last?.split(separator: ":").compactMap { Int($0) } ?? []
        guard let days, (2...3).contains(clock.count) else { return nil }
        return days * 86_400 + clock.reduce(0) { $0 * 60 + $1 }
    }

    enum ScanError: Error { case toolFailed(String, Int32) }
}

extension Int {
    var shortDuration: String {
        switch self {
        case ..<60: "<1m"
        case ..<3_600: "\(self / 60)m"
        case ..<86_400 where self % 3_600 < 60: "\(self / 3_600)h"
        case ..<86_400: "\(self / 3_600)h " + String(format: "%02dm", self % 3_600 / 60)
        default: "\(self / 86_400)d"
        }
    }
}
