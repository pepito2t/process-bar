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
}

@Test func recognisesClaudeSessions() throws {
    let attached = try row("65038 64954 20:26:59 18.1 473520 ttys002 thomas S+ claude")
    #expect(attached.isClaudeSession && !attached.isDetached)
    #expect(try row("9999 1 3-01:00:00 0.0 1000 ?? thomas S claude --resume").isDetached)
}

@Test func colourStatusFollowsStateAndActivity() throws {
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas R+ vite").status == .active)
    #expect(try row("1 2 01:00 18.1 100 ttys001 thomas S+ claude").status == .active)
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas S+ claude").status == .waiting)
    #expect(try row("1 2 01:00 0.0 100 ttys001 thomas T node").status == .stopped)
    #expect(try row("1 2 01:00 0.0 0 ?? thomas Z node").status == .stopped)
}

@Test func summarySaysWhereAndWho() throws {
    var vite = try row("56020 1 02-20:05:35 0.0 3392 ?? thomas S npm exec vite --port 5173 --strictPort")
    vite.workingDirectory = "/Users/t/Developer/MasterJAM/web"
    #expect(vite.summary(home: "/Users/t") == "MasterJAM/web")
    var session = try row("65038 64954 20:26:59 18.1 473520 ttys002 thomas S+ claude")
    session.workingDirectory = "/Users/t/Developer/MasterJAM"
    #expect(session.summary(home: "/Users/t") == "MasterJAM · terminal ttys002")
    var server = try row("36590 36588 01:00 0.0 1 ?? thomas S node /x/bin/pnpm dev")
    server.workingDirectory = "/Users/t/Developer/TMBK/folio"
    server.launchedByClaude = true
    #expect(server.summary(home: "/Users/t") == "TMBK/folio · lancé par Claude")
    #expect(try row("22125 21861 01:00 0.0 1 ttys002 thomas S+ ssh cyclops@hepaistos").summary(home: "/Users/t") == "terminal ttys002")
}

@Test func namesSayWhatRuns() throws {
    #expect(try row("1 1 01:00 0.0 1 ?? t S node /Users/t/.nvm/versions/node/v22/bin/pnpm preview --port 4199").name == "pnpm preview")
    #expect(try row("1 1 01:00 0.0 1 ?? t S node /x/node_modules/.bin/../vite/bin/vite.js preview").name == "vite")
    #expect(try row("1 1 01:00 0.0 1 ?? t S npm run dev").name == "npm run dev")
    #expect(try row("1 1 01:00 0.0 1 ?? t S npm exec vite --port 5173").name == "npm exec vite")
    #expect(try row("1 1 01:00 0.0 1 ?? t S /usr/bin/python3 -u manage.py runserver").name == "manage")
    #expect(try row("1 1 01:00 0.0 1 ?? t S env PORT=3000 NODE_ENV=dev node server.js").name == "server")
    #expect(try row("1 1 01:00 0.0 1 ttys001 t S+ claude --continue").isClaudeSession)
}

@Test func commandsAreWhatAShellStarted() throws {
    let command = { (line: String, parent: String) in
        ProcessScanner.isCommand(try row(line), parent: try row(parent), user: "thomas")
    }
    let terminal = "21861 21860 01:00 0.0 1 ttys002 thomas Ss -zsh"
    let claudeShell = "36588 94161 01:00 0.0 1 ?? thomas S /bin/zsh -c source /Users/thomas/.claude/shell-snapshots/s.sh && eval 'pnpm dev'"
    #expect(try command("22125 21861 01:00 0.0 1 ttys002 thomas S+ ssh cyclops@hepaistos", terminal))
    #expect(try command("36590 36588 01:00 0.0 1 ?? thomas S node /x/bin/pnpm dev", claudeShell))
    #expect(try row(claudeShell).isClaudeShell)
    #expect(try !command("2 1 01:00 0.0 1 ttys002 thomas S+ vite", "1 9 01:00 0.0 1 ttys002 thomas S+ sh -c vite"))
    #expect(try !command("48841 45813 01:00 0.0 1 ttys001 thomas S+ claude --continue", terminal))
    #expect(try !command("48932 48841 01:00 0.0 1 ttys001 thomas S+ npm exec chrome-devtools-mcp", "48841 45813 01:00 0.0 1 ttys001 thomas S+ claude"))
    #expect(try !command("21862 21861 01:00 0.0 1 ttys002 thomas S+ bash", terminal))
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
