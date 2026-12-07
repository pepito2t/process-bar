import Foundation

struct ProcessRow: Identifiable, Hashable, Sendable {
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

    var id: Int32 { pid }

    var name: String {
        if let app = command.range(of: ".app/Contents/MacOS/") {
            return String(command[app.upperBound...]).components(separatedBy: " -").first ?? command
        }
        let executable = command.split(separator: " ").first.map(String.init) ?? command
        return (executable as NSString).lastPathComponent
    }

    var isClaudeSession: Bool { name == "claude" }
    var isDetached: Bool { tty == "??" || parentPid == 1 }

    /// What it is: the project folder it runs in and, for anything but a Claude session, its arguments.
    func summary(home: String = NSHomeDirectory()) -> String {
        var folder = workingDirectory
        for prefix in [home + "/Developer/", home + "/"] where folder.hasPrefix(prefix) {
            folder = String(folder.dropFirst(prefix.count))
            break
        }
        if folder == home { folder = "~" }
        if folder == "/" { folder = "" }
        let parts = isClaudeSession
            ? [folder, isDetached ? "détachée" : "terminal \(tty)"]
            : [String(arguments.prefix(40)), folder]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var arguments: String {
        if let app = command.range(of: ".app/Contents/MacOS/") {
            return String(command[app.upperBound...]).dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        }
        return command.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
    }

    var status: Status {
        if state.hasPrefix("T") || state.hasPrefix("Z") { return .stopped }
        return state.hasPrefix("R") || cpuPercent >= 1 ? .active : .waiting
    }

    enum Status { case active, waiting, stopped }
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
        guard row.parentPid == 1, row.user == user, !row.isClaudeSession, !launchdJobs.contains(row.pid) else { return false }
        let identity = row.executablePath + " " + row.command
        if leftoverAppPatterns.contains(where: identity.contains) { return true }
        if identity.contains(".app/Contents/") { return false }
        return !keptPatterns.contains(where: identity.contains)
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

    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ScanError.toolFailed(tool, process.terminationStatus) }
        return String(decoding: data, as: UTF8.self)
    }

    static func executablePath(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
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
        case ..<3_600: "\(self / 60) min"
        case ..<86_400: "\(self / 3_600) h"
        default: "\(self / 86_400) j"
        }
    }
}
