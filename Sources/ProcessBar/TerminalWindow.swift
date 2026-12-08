import AppKit

/// Brings back the terminal tab a process runs in, whichever terminal hosts it.
enum TerminalWindow {
    enum App: Sendable { case bundle(String), process(Int32) }
    enum RevealError: Error { case noTerminal }

    /// The terminal is found by walking up the process's parents. tmux, screen, Rex, Terminal, iTerm2 and WezTerm
    /// select the exact tab; any other terminal app (Ghostty, kitty, Warp, an editor…) raises its window
    /// whose title holds `folder`, which needs the Accessibility permission.
    static func focus(pid: Int32, folder: String) throws -> App {
        let chain = ProcessScanner.lineage(of: pid)
        let hosts = chain.map { (pid: $0, path: ProcessScanner.executablePath(of: $0)) }
        // A background command has no terminal of its own; the shell or agent that started it does.
        let device = chain.lazy.compactMap(ProcessScanner.terminalDevice(of:)).first
        // Inside tmux the chain ends at the tmux server, a daemon; the client attached to it runs in the terminal.
        if let server = hosts.last, (server.path as NSString).lastPathComponent == "tmux" {
            return try focus(pid: focusTmuxPane(holding: Set(chain), cli: server.path), folder: folder)
        }
        // Started with `screen`, the server keeps the terminal's client as parent; reattached with `-r`, it sits under launchd.
        // Either way the tab is found from the client, whose tty is the tab's, not the window's.
        if let index = hosts.firstIndex(where: { ($0.path as NSString).lastPathComponent == "screen" }) {
            let server = hosts[index]
            try selectScreenWindow(of: chain, cli: server.path)
            let client = try index + 1 < chain.count ? chain[index + 1] : screenClient(of: server.pid, cli: server.path)
            return try focus(pid: client, folder: folder)
        }
        if let server = hosts.first(where: { $0.path.contains("com.superlogical.rex") }) {
            try focusRexBlock(holding: Set(chain), cli: server.path)
            return .bundle("com.superlogical.rex")
        }
        if let device, hosts.contains(where: { $0.path.contains("/Terminal.app/") }) {
            try runAppleScript(terminalTab(device))
            return .bundle("com.apple.Terminal")
        }
        if let device, hosts.contains(where: { $0.path.contains("iTerm") }) {
            try runAppleScript(iTermSession(device))
            return .bundle("com.googlecode.iterm2")
        }
        if let device, let gui = hosts.first(where: { $0.path.hasSuffix("/wezterm-gui") }) {
            try focusWezTermPane(device, cli: (gui.path as NSString).deletingLastPathComponent + "/wezterm")
            return .process(gui.pid)
        }
        // A regular app, not a helper such as VS Code's `Code Helper.app` that hosts its terminals.
        guard let app = chain.first(where: { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }) else {
            throw RevealError.noTerminal
        }
        raiseWindow(of: app, titled: folder)
        return .process(app)
    }

    private static func raiseWindow(of app: Int32, titled folder: String) {
        guard !folder.isEmpty else { return }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return }
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app), kAXWindowsAttribute as CFString, &windows) == .success,
              let windows = windows as? [AXUIElement] else { return }
        for window in windows {
            var title: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success,
               let title = title as? String, title.contains(folder) {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return
            }
        }
    }

    /// Each Rex terminal block reports the process it started (its `login`), which is one of our ancestors.
    /// The server's own binary is the `rex` CLI.
    static func focusRexBlock(holding chain: Set<Int32>, cli: String) throws {
        struct Clients: Decodable {
            struct Client: Decodable { struct Info: Decodable { let kind: String?; let platform: String? }; let clientId: String; let info: Info? }
            let clients: [Client]
        }
        struct Sessions: Decodable { struct Session: Decodable { let sessionId: String }; let sessions: [Session] }
        struct Blocks: Decodable { struct Block: Decodable { let blockId: String; let flavor: String; let windowId: String? }; let blocks: [Block] }
        struct Process: Decodable { struct Child: Decodable { let pid: Int32 }; let child: Child? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read<T: Decodable>(_ type: T.Type, _ arguments: [String]) throws -> T {
            try decoder.decode(type, from: Data(ProcessScanner.run(cli, arguments).utf8))
        }
        for session in try read(Sessions.self, ["ls", "--json"]).sessions {
            for block in try read(Blocks.self, ["block", "ls", "-s", session.sessionId, "--json"]).blocks where block.flavor.contains("terminal") {
                let process: Process
                do {
                    process = try read(Process.self, ["block", "call", "process", "--block", block.blockId])
                } catch {
                    continue // a block whose program already ended has no process to report
                }
                guard let child = process.child, chain.contains(child.pid) else { continue }
                // Focusing only moves the server's focus; the app shows another tab until it is asked to go there.
                if let window = block.windowId {
                    // `rex do` refuses to guess when a paired iPhone is also connected, so name the Mac app.
                    let mac = try read(Clients.self, ["client", "ls", "--json"]).clients
                        .first { $0.info?.kind == "app" && $0.info?.platform == "macos" }
                    let client = mac.map { ["-C", $0.clientId] } ?? []
                    _ = try ProcessScanner.run(cli, client + ["do", "session.select", "session_id=" + session.sessionId, "window_id=" + window])
                }
                _ = try ProcessScanner.run(cli, ["focus", block.blockId])
                return
            }
        }
        throw RevealError.noTerminal
    }

    /// Switches a tmux client to the pane holding the process and returns that client's pid.
    /// shortcut: only the default socket, a server started with `-L`/`-S` is not found; read its arguments if someone needs it.
    static func focusTmuxPane(holding chain: Set<Int32>, cli: String) throws -> Int32 {
        func list(_ arguments: [String]) throws -> [[String]] {
            try ProcessScanner.run(cli, arguments).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { $0.count == 3 }
        }
        guard let pane = try list(["list-panes", "-a", "-F", "#{pane_pid} #{session_id} #{pane_id}"])
            .first(where: { Int32($0[0]).map(chain.contains) == true }) else { throw RevealError.noTerminal }
        let clients = try list(["list-clients", "-F", "#{client_pid} #{session_id} #{client_tty}"])
        // A client already on that session moves; the others stay where they are.
        guard let client = clients.first(where: { $0[1] == pane[1] }) ?? clients.first, let pid = Int32(client[0]) else {
            throw RevealError.noTerminal
        }
        _ = try ProcessScanner.run(cli, ["switch-client", "-c", client[2], "-t", pane[2]])
        return pid
    }

    /// screen hands every process of a window its session (`STY`) and number (`WINDOW`); macOS hides
    /// that from Apple's own binaries, so a window running only those stays where it is.
    static func selectScreenWindow(of chain: [Int32], cli: String) throws {
        let lines = try ProcessScanner.run("/bin/ps", ["-ww", "-E", "-o", "command=", "-p", chain.map(String.init).joined(separator: ",")],
                                           okStatuses: [0, 1])
        for line in lines.split(separator: "\n") {
            let words = line.split(separator: " ")
            guard let session = words.last(where: { $0.hasPrefix("STY=") })?.dropFirst(4),
                  let window = words.last(where: { $0.hasPrefix("WINDOW=") })?.dropFirst(7) else { continue }
            _ = try ProcessScanner.run(cli, ["-S", String(session), "-X", "select", String(window)])
            return
        }
    }

    /// The client is the other screen process on the terminal the server writes to.
    static func screenClient(of server: Int32, cli: String) throws -> Int32 {
        let terminals = try ProcessScanner.run("/usr/sbin/lsof", ["-p", String(server), "-Fn"], okStatuses: [0, 1])
            .split(separator: "\n").filter { $0.hasPrefix("n/dev/ttys") }.map { String($0.dropFirst()) }
        for terminal in terminals {
            let holders = try ProcessScanner.run("/usr/sbin/lsof", ["-t", terminal], okStatuses: [0, 1]).split(separator: "\n").compactMap { Int32($0) }
            if let client = holders.first(where: { $0 != server && ProcessScanner.executablePath(of: $0) == cli }) { return client }
        }
        throw RevealError.noTerminal
    }

    private static func focusWezTermPane(_ device: String, cli: String) throws {
        struct Pane: Decodable { let paneId: Int; let ttyName: String? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let panes = try decoder.decode([Pane].self, from: Data(ProcessScanner.run(cli, ["cli", "list", "--format", "json"]).utf8))
        guard let pane = panes.first(where: { $0.ttyName == device }) else { throw RevealError.noTerminal }
        _ = try ProcessScanner.run(cli, ["cli", "activate-pane", "--pane-id", String(pane.paneId)])
    }

    static func terminalTab(_ device: String) -> String {
        """
        tell application id "com.apple.Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(device)" then
                        set selected tab of w to t
                        set index of w to 1
                        activate
                        return
                    end if
                end repeat
            end repeat
        end tell
        error "no tab on \(device)"
        """
    }

    static func iTermSession(_ device: String) -> String {
        """
        tell application id "com.googlecode.iterm2"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(device)" then
                            select w
                            select t
                            select s
                            activate
                            return
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        error "no session on \(device)"
        """
    }

    private static func runAppleScript(_ script: String) throws {
        _ = try ProcessScanner.run("/usr/bin/osascript", ["-e", script])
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
