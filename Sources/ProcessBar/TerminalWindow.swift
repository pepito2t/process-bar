import AppKit

/// Brings back the terminal a process runs in.
enum TerminalWindow {
    enum App: Sendable { case bundle(String), process(Int32) }
    enum RevealError: Error { case noTerminal }

    /// The exact Rex block when the process ran in Rex (it inherits `REX_BLOCK`), otherwise the app that started it.
    static func focus(pid: Int32) throws -> App {
        let environment = ProcessScanner.environment(of: pid)
        if let block = environment["REX_BLOCK"], let directory = environment["REX_BIN_DIR"] {
            let server = environment["REX_SERVER"].map { ["-S", $0] } ?? []
            _ = try ProcessScanner.run(directory + "/rex", server + ["focus", block])
            return .bundle("com.superlogical.rex")
        }
        var ancestor = pid
        while let parent = ProcessScanner.parentPid(of: ancestor), parent > 1 {
            ancestor = parent
            if ProcessScanner.executablePath(of: ancestor).contains(".app/Contents/MacOS/") { return .process(ancestor) }
        }
        throw RevealError.noTerminal
    }

    static let rex = NSHomeDirectory()
        + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"

    /// Runs `command` in a new terminal: a Rex block when Rex is installed, else a Terminal.app window.
    /// `keepOpen` leaves the output readable after the command ends, as a failed build needs.
    static func open(_ command: [String], title: String, keepOpen: Bool = false) throws -> App {
        if FileManager.default.isExecutableFile(atPath: rex) {
            _ = try ProcessScanner.run(rex, ["run", "--label", title] + (keepOpen ? ["--keep-open"] : []) + ["--"] + command)
            return .bundle("com.superlogical.rex")
        }
        let line = command.map(quoted).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        _ = try ProcessScanner.run("/usr/bin/osascript", ["-e", "tell application \"Terminal\" to do script \"\(line)\""])
        return .bundle("com.apple.Terminal")
    }

    @MainActor static func activate(_ app: App) {
        let running = switch app {
        case .bundle(let identifier): NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first
        case .process(let pid): NSRunningApplication(processIdentifier: pid)
        }
        running?.activate()
    }
}
