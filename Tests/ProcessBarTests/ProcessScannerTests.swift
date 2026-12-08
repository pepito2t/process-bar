import AppKit
import Testing
@testable import ProcessBar

private func row(_ line: String) throws -> ProcessRow {
    try #require(ProcessScanner.parse(line))
}

@Test func parsesElapsedTimes() {
    #expect(ProcessScanner.seconds(fromElapsed: "05:07") == 307)
    #expect(ProcessScanner.seconds(fromElapsed: "20:26:59") == 73_619)
    #expect(ProcessScanner.seconds(fromElapsed: "14-19:37:51") == 14 * 86_400 + 70_671)
    #expect(ProcessScanner.seconds(fromElapsed: "bad") == nil)
}

@Test func parsesACommandWithSpaces() throws {
    let chrome = try row("10501 1 01-11:06:52 0.0 49008 ?? thomas S /Users/thomas/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing --headless")
    #expect(chrome.pid == 10501 && chrome.parentPid == 1 && chrome.memoryKB == 49008)
    #expect(chrome.name == "Google Chrome for Testing")
}

@Test func flagsLeftoversButNotAppsOrServices() throws {
    let orphan = { (line: String) in ProcessScanner.isOrphan(try row(line), user: "thomas", launchdJobs: [71677]) }
    #expect(try orphan("56020 1 02-20:05:35 0.0 3392 ?? thomas S npm exec vite --port 5173 --strictPort"))
    #expect(try orphan("84695 1 14-19:37:57 0.0 224 ?? thomas S /opt/homebrew/opt/git/libexec/git-core/git-daemon --base-path=/tmp"))
    #expect(try orphan("10501 1 01-11:06:52 0.0 49008 ?? thomas S /Users/thomas/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"))
    #expect(try !orphan("40214 1 02-18:03:03 18.8 159248 ?? thomas S /Applications/Rex.app/Contents/MacOS/Rex"))
    #expect(try !orphan("47843 1 06-08:30:50 0.0 13728 ?? thomas S /opt/homebrew/bin/limactl hostagent --pidfile x"))
    #expect(try !orphan("3450 3303 22:22 0.0 19440 ?? thomas S /usr/local/bin/node watchdog.js"))
    #expect(try !orphan("300 1 01:00 0.0 100 ?? root S /usr/sbin/cfprefsd daemon"))
    var daemon = try row("11985 1 03:00 0.0 100 ?? thomas S cloudphotod")
    daemon.executablePath = "/System/Library/PrivateFrameworks/CloudPhotoServices.framework/cloudphotod"
    #expect(!ProcessScanner.isOrphan(daemon, user: "thomas", launchdJobs: []))
    #expect(try !orphan("71677 1 18-00:00:00 0.0 100 ?? thomas S /usr/bin/ssh-agent -l"))
    #expect(try !orphan("19447 1 29:37 0.0 100 ?? thomas S caffeinate -is -w 56205 -t 1800"))
    #expect(try orphan("19448 1 29:37 0.0 100 ?? thomas S caffeinate -i"))
    var tmux = try row("41977 1 01:00 0.0 100 ?? thomas Ss tmux new-session -d -s a")
    tmux.executablePath = "/opt/homebrew/Cellar/tmux/3.8/bin/tmux"
    #expect(!ProcessScanner.isOrphan(tmux, user: "thomas", launchdJobs: []))
    var screen = try row("68255 1 01:00 0.0 100 ?? thomas Ss SCREEN -dmS pbs")
    screen.executablePath = "/usr/bin/screen"
    #expect(!ProcessScanner.isOrphan(screen, user: "thomas", launchdJobs: []))
}

@Test func recognisesClaudeSessions() throws {
    let attached = try row("65038 64954 20:26:59 18.1 473520 ttys002 thomas S+ claude")
    #expect(attached.isAgentSession && !attached.isDetached)
    #expect(try row("9999 1 3-01:00:00 0.0 1000 ?? thomas S claude --resume").isDetached)
}

@Test func colourStatusFollowsStateAndActivity() throws {
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas R+ vite").status == .active)
    #expect(try row("1 2 01:00 18.1 100 ttys001 thomas S+ claude").status == .active)
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas S+ claude").status == .waiting)
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas T node").status == .stopped)
    var thinking = try row("1 2 01:00 0.0 100 ttys001 thomas S+ claude")
    thinking.agentStatus = "busy"
    #expect(thinking.status == .active)
    var idle = try row("1 2 01:00 18.1 100 ttys001 thomas S+ claude")
    idle.agentStatus = "idle"
    #expect(idle.status == .waiting)
    #expect(try row("1 2 01:00 0.0 0 ?? thomas Z node").status == .stopped)
}

@Test func summaryNamesTheProject() throws {
    var vite = try row("56020 1 02-20:05:35 0.0 3392 ?? thomas S npm exec vite --port 5173 --strictPort")
    vite.workingDirectory = "/Users/t/Developer/TMBK/folio/frontend"
    vite.gitRoot = "/Users/t/Developer/TMBK/folio"
    #expect(vite.summary(home: "/Users/t") == "folio/frontend")
    var session = try row("65038 64954 20:26:59 18.1 473520 ttys002 thomas S+ claude")
    session.workingDirectory = "/Users/t/Developer/process-bar"
    session.gitRoot = session.workingDirectory
    #expect(session.summary(home: "/Users/t") == "process-bar")
    var server = try row("36590 36588 01:00 0.0 1 ?? thomas S node /x/bin/pnpm dev")
    server.workingDirectory = "/Users/t/Downloads/scratch"
    server.launchedBy = "Codex"
    #expect(server.summary(home: "/Users/t") == "scratch · started by Codex")
    var ssh = try row("22125 21861 01:00 0.0 1 ttys002 thomas S+ ssh cyclops@hepaistos")
    ssh.workingDirectory = "/Users/t"
    #expect(ssh.summary(home: "/Users/t") == "~")
}

@Test func findsTheEnclosingRepository() throws {
    let repository = FileManager.default.temporaryDirectory.appendingPathComponent("process-bar-\(getpid())")
    let nested = repository.appendingPathComponent("frontend/src")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repository.appendingPathComponent(".git"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repository) }
    #expect(ProcessScanner.gitRoot(of: nested.path) == repository.path)
    #expect(ProcessScanner.gitRoot(of: "/usr/bin") == nil)
    #expect(ProcessScanner.gitRoot(of: "") == nil)
}

@Test func lineageClimbsToLaunchd() {
    let chain = ProcessScanner.lineage(of: getpid())
    #expect(chain.first == getpid())
    #expect(getppid() <= 1 || chain.dropFirst().first == getppid())
    #expect(!chain.contains(1) && !chain.contains(0))
    #expect(ProcessScanner.parentPid(of: 1) == 0)
}

@Test func terminalScriptCompiles() throws {
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
    let output = FileManager.default.temporaryDirectory.appendingPathComponent("tab-\(getpid()).scpt")
    defer { try? FileManager.default.removeItem(at: output) }
    compiler.arguments = ["-o", output.path, "-e", TerminalWindow.terminalTab("/dev/ttys002")]
    try compiler.run()
    compiler.waitUntilExit()
    #expect(compiler.terminationStatus == 0)
}

@Test func parsesDockerContainers() throws {
    let output = #"""
    {"ID":"ced60201a9c6","Image":"greenmail/standalone:2.1.4","Names":"orbit-greenmail","Labels":"org.opencontainers.image.version=22.04","Ports":"0.0.0.0:3025->3025/tcp, [::]:3025->3025/tcp, 3110/tcp, 0.0.0.0:3143->3143/tcp","State":"running","Status":"Up 4 hours"}
    {"ID":"7ace088d810b","Image":"postgres:16","Labels":"com.docker.compose.project.config_files=/p/in-vent/compose.yml,/p/in-vent/compose.dev.yml,com.docker.compose.project.working_dir=/p/in-vent,com.docker.compose.project=in-vent,com.docker.compose.service=db","Names":"in-vent-db-1","Ports":"","State":"exited","Status":"Exited (0) 2 hours ago"}
    """#
    let containers = try Docker.parse(output)
    #expect(containers.map(\.name) == ["orbit-greenmail", "in-vent-db-1"])
    #expect(containers[0].isRunning && containers[0].ports == [3025, 3143])
    #expect(!containers[1].isRunning && containers[1].ports.isEmpty)
    #expect(containers[0].compose == nil)
    let compose = try #require(containers[1].compose)
    #expect(compose == Container.Compose(project: "in-vent", service: "db", folder: "/p/in-vent",
                                         files: ["/p/in-vent/compose.yml", "/p/in-vent/compose.dev.yml"]))
    #expect(compose.arguments == ["compose", "--project-directory", "/p/in-vent", "--project-name", "in-vent",
                                  "--file", "/p/in-vent/compose.yml", "--file", "/p/in-vent/compose.dev.yml"])
}

@Test func namesSayWhatRuns() throws {
    #expect(try row("1 1 01:00 0.0 1 ?? t S node /Users/t/.nvm/versions/node/v22/bin/pnpm preview --port 4199").name == "pnpm preview")
    #expect(try row("1 1 01:00 0.0 1 ?? t S node /x/node_modules/.bin/../vite/bin/vite.js preview").name == "vite")
    #expect(try row("1 1 01:00 0.0 1 ?? t S npm run dev").name == "npm run dev")
    #expect(try row("1 1 01:00 0.0 1 ?? t S npm exec vite --port 5173").name == "npm exec vite")
    #expect(try row("1 1 01:00 0.0 1 ?? t S /usr/bin/python3 -u manage.py runserver").name == "manage")
    #expect(try row("1 1 01:00 0.0 1 ?? t S env PORT=3000 NODE_ENV=dev node server.js").name == "server")
    #expect(try row("1 1 01:00 0.0 1 ttys002 t S+ ssh cyclops@hepaistos").name == "ssh cyclops@hepaistos")
    #expect(try row("1 1 01:00 0.0 1 ttys002 t S+ ssh -p 2222 -i /k/id -L 8080:localhost:80 prod-2 uptime").name == "ssh prod-2")
    #expect(try row("1 1 01:00 0.0 1 ttys002 t S+ ssh -v").name == "ssh")
    #expect(try row("1 1 01:00 0.0 1 ttys001 t S+ claude --continue").title == "Claude Code")
    #expect(try row("1 1 01:00 0.0 1 ttys001 t S+ /opt/homebrew/bin/codex").isAgentSession)
}

@Test func commandsAreWhatAShellStarted() throws {
    let command = { (line: String, parent: String, grandparent: String) in
        ProcessScanner.isCommand(try row(line), parent: try row(parent), grandparent: try row(grandparent), user: "thomas")
    }
    let login = "21860 1 01:00 0.0 1 ttys002 root Ss login -pf thomas"
    let terminal = "21861 21860 01:00 0.0 1 ttys002 thomas Ss -zsh"
    let claude = "94161 92062 01:00 0.0 1 ttys007 thomas S+ claude"
    let claudeShell = "36588 94161 01:00 0.0 1 ?? thomas S /bin/zsh -c source /Users/thomas/.claude/shell-snapshots/s.sh && eval 'pnpm dev'"
    let codexShell = "500 400 01:00 0.0 1 ?? thomas S /bin/bash -lc 'npm run dev'"
    let codex = "400 300 01:00 0.0 1 ttys003 thomas S+ codex"
    #expect(try command("22125 21861 01:00 0.0 1 ttys002 thomas S+ ssh cyclops@hepaistos", terminal, login))
    #expect(try command("36590 36588 01:00 0.0 1 ?? thomas S node /x/bin/pnpm dev", claudeShell, claude))
    #expect(try command("501 500 01:00 0.0 1 ?? thomas S npm run dev", codexShell, codex))
    #expect(try !command("2 1 01:00 0.0 1 ttys002 thomas S+ vite", "1 9 01:00 0.0 1 ttys002 thomas S+ sh -c vite", "9 8 01:00 0.0 1 ttys002 thomas S+ npm run dev"))
    #expect(try !command("48841 45813 01:00 0.0 1 ttys001 thomas S+ claude --continue", terminal, login))
    #expect(try !command("48932 94161 01:00 0.0 1 ttys001 thomas S+ npm exec chrome-devtools-mcp", claude, terminal))
    #expect(try !command("21862 21861 01:00 0.0 1 ttys002 thomas S+ bash", terminal, login))
}

@Test func subagentsSitUnderTheirAgent() throws {
    let terminal = try row("10 9 05:00:00 0.0 1 ttys001 t Ss -zsh")
    let main = try row("11 10 04:00:00 0.0 1 ttys001 t S+ claude")
    let shell = try row("12 11 01:00 0.0 1 ?? t S /bin/zsh -c claude -p review")
    let sub = try row("13 12 01:00 0.0 1 ?? t S claude -p review")
    let other = try row("20 19 03:00:00 0.0 1 ttys002 t S+ codex")
    let byPid = Dictionary(uniqueKeysWithValues: [terminal, main, shell, sub, other].map { ($0.pid, $0) })
    let nested = ProcessScanner.nestSubagents([main, other, sub], byPid: byPid)
    #expect(nested.map(\.pid) == [11, 13, 20])
    #expect(nested.map(\.parentAgent) == [nil, 11, nil])
    #expect(nested[1].summary(home: "/Users/t") == "sub-agent")
}

@Test func readsRunningClaudeSubagents() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("claude-home-\(getpid())")
    defer { try? FileManager.default.removeItem(at: home) }
    let folder = home.appendingPathComponent("projects/-Users-t-orbit/s-1/subagents")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: home.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    try Data(#"{"pid":42,"sessionId":"s-1","cwd":"/Users/t/orbit","status":"busy"}"#.utf8).write(to: home.appendingPathComponent("sessions/42.json"))
    let agents = [
        ("a1", #"{"description":"Forges unifiées","model":"opus","spawnDepth":1}"#),
        ("a2", #"{"description":"API docs","model":"sonnet","spawnDepth":2}"#),
        ("a3", #"{"description":"Done already","spawnDepth":1,"finished":true}"#),
        ("a4", #"{"description":"Killed long ago","spawnDepth":1}"#),
    ]
    for (id, meta) in agents {
        try Data(meta.utf8).write(to: folder.appendingPathComponent("agent-\(id).meta.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("agent-\(id).jsonl"))
    }
    let now = Date()
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3_600)],
                                          ofItemAtPath: folder.appendingPathComponent("agent-a4.jsonl").path)
    let session = try #require(ClaudeSubagents.session(of: 42, claudeHome: home))
    #expect(session.status == "busy")
    let running = ClaudeSubagents.running(in: session, claudeHome: home, now: now)
    #expect(running.map(\.description) == ["Forges unifiées", "API docs"])
    #expect(running.map(\.model) == ["opus", "sonnet"])
    #expect(ClaudeSubagents.session(of: 7, claudeHome: home) == nil)
}

@Test func durationsReadLikeTheDesign() {
    #expect(30.shortDuration == "<1m")
    #expect((42 * 60).shortDuration == "42m")
    #expect((4 * 3_600 + 30).shortDuration == "4h")
    #expect((2 * 3_600 + 5 * 60).shortDuration == "2h 05m")
    #expect((3 * 86_400 + 7).shortDuration == "3d")
}

@Test func menuBarIconGrowsWithTheOrphanCount() {
    let calm = MenuBarIcon.image(orphans: 0)
    let alert = MenuBarIcon.image(orphans: 3)
    #expect(calm.size == NSSize(width: 18, height: 18) && calm.isTemplate)
    #expect(alert.size.width > 21 && alert.size.height == 18)
}

@Test func treeCoversEveryDescendant() throws {
    let pnpm = try row("10 1 01:00 0.0 1 ?? t S pnpm dev")
    let vite = try row("11 10 01:00 0.0 1 ?? t S vite")
    let api = try row("12 11 01:00 0.0 1 ?? t S tsx")
    let listening = ProcessScanner.parsePorts("p11\nf13\nn127.0.0.1:5173\np12\nf28\nn*:8787\nf29\nn[::1]:8787\np99\nn*:22\n")
    #expect(listening == [11: [5173], 12: [8787], 99: [22]])
    let children = Dictionary(grouping: [pnpm, vite, api], by: \.parentPid)
    #expect(Set(ProcessScanner.descendants(of: 10, children: children)) == [11, 12])
    #expect(ProcessScanner.descendants(of: 12, children: children).isEmpty)
}

@Test func launchdAgentsAreNotOrphans() throws {
    let postgres = try row("4242 1 02:00:00 0.0 9000 ?? thomas Ss /opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16")
    #expect(!ProcessScanner.isOrphan(postgres, user: "thomas", launchdJobs: [4242]))
    #expect(ProcessScanner.isOrphan(postgres, user: "thomas", launchdJobs: []))
}

@Test func relaunchesOnlyCommandsAShellReadsTheSame() throws {
    #expect(try row("1 1 01:00 0.0 1 ?? t S node server.js --port 3000").relaunchesAsIs)
    #expect(try !row("1 1 01:00 0.0 1 ?? t S sh -c vite build && node server").relaunchesAsIs)
    #expect(try !row("1 1 01:00 0.0 1 ?? t S node a.js --name a;rm x").relaunchesAsIs)
    #expect(try !row("1 1 01:00 0.0 1 ?? t S vitest -t $(whoami)").relaunchesAsIs)
}
