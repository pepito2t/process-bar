import Foundation
import Testing
@testable import ProcessBar

@Test func killsAProcessThatIgnoresSigterm() throws {
    let stubborn = Process()
    stubborn.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    stubborn.arguments = ["-e", "$SIG{TERM} = 'IGNORE'; sleep 60"]
    try stubborn.run()
    usleep(200_000)
    kill(stubborn.processIdentifier, SIGTERM)

    ProcessModel.killIfStillRunning([stubborn.processIdentifier])
    stubborn.waitUntilExit()

    #expect(stubborn.terminationReason == .uncaughtSignal && stubborn.terminationStatus == SIGKILL)
}

@Test func killsChildrenThatOutliveTheirParent() throws {
    let parent = Process()
    parent.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    parent.arguments = ["-e", "$SIG{TERM} = 'IGNORE'; my $child = fork(); if ($child == 0) { $SIG{TERM} = 'IGNORE'; sleep 60; exit } print \"$child\\n\"; $| = 1; sleep 60"]
    let output = Pipe()
    parent.standardOutput = output
    try parent.run()
    let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let child = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))

    ProcessModel.killIfStillRunning([parent.processIdentifier, child])
    parent.waitUntilExit()

    #expect(kill(child, 0) != 0)
}

@Test func relaunchesANameWithASlash() throws {
    let marker = "61.\(getpid())"
    let log = NSHomeDirectory() + "/Library/Logs/ProcessBar-pnpm @scope-api.log"
    defer { try? FileManager.default.removeItem(atPath: log) }

    try ProcessModel.relaunch("sleep \(marker)", in: NSTemporaryDirectory(), name: "pnpm @scope/api")
    usleep(500_000)

    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    pgrep.arguments = ["-f", "sleep \(marker)"]
    try pgrep.run()
    pgrep.waitUntilExit()
    #expect(pgrep.terminationStatus == 0, "the relaunched command is not running")
    #expect(FileManager.default.fileExists(atPath: log))
}

/// A stand-in `rex` that answers like the real one and logs every call, to follow the whole Rex lookup.
@Test func focusesTheRexBlockHoldingTheProcess() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fake-rex-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let calls = folder.appendingPathComponent("calls.log")
    let cli = folder.appendingPathComponent("rex")
    try """
    #!/bin/sh
    echo "$*" >> '\(calls.path)'
    case "$*" in
      "ls --json") echo '{"sessions":[{"session_id":"session:a"},{"session_id":"session:b"}]}' ;;
      "block ls -s session:a --json") echo '{"blocks":[{"block_id":"block:1","flavor":"com.superlogical.terminal.shell","window_id":"window:1"}]}' ;;
      "block ls -s session:b --json") echo '{"blocks":[{"block_id":"block:2","flavor":"com.superlogical.terminal.shell","window_id":"window:2"},{"block_id":"block:3","flavor":"com.superlogical.browser"}]}' ;;
      "block call process --block block:1") echo '{"child":{"pid":111}}' ;;
      "block call process --block block:2") echo '{"child":{"pid":222}}' ;;
      "client ls --json") echo '{"clients":[{"client_id":"client:phone","info":{"kind":"app","platform":"ios"}},{"client_id":"client:mac","info":{"kind":"app","platform":"macos"}}]}' ;;
      *) ;;
    esac
    """.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

    try TerminalWindow.focusRexBlock(holding: [999, 222, 1], cli: cli.path)

    let log = try String(contentsOf: calls, encoding: .utf8)
    #expect(log.contains("-C client:mac do session.select session_id=session:b window_id=window:2"))
    #expect(log.hasSuffix("focus block:2\n"))
    #expect(!log.contains("block:3"))
    #expect(throws: TerminalWindow.RevealError.self) { try TerminalWindow.focusRexBlock(holding: [5], cli: cli.path) }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux")))
func switchesTheTmuxClientToThePaneHoldingTheProcess() throws {
    let tmux = "/opt/homebrew/bin/tmux"
    // tmux sockets must fit in 104 bytes, which the usual temporary folder does not leave room for.
    let folder = "/tmp/pb-tmux-\(getpid())"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    setenv("TMUX_TMPDIR", folder, 1)
    let attached = Process()
    defer {
        _ = try? ProcessScanner.run(tmux, ["kill-server"])
        attached.terminate()
        unsetenv("TMUX_TMPDIR")
        try? FileManager.default.removeItem(atPath: folder)
    }
    _ = try ProcessScanner.run(tmux, ["new-session", "-d", "-s", "a", "sleep 300"])
    _ = try ProcessScanner.run(tmux, ["new-window", "-t", "a", "sleep 300"])
    _ = try ProcessScanner.run(tmux, ["new-session", "-d", "-s", "b", "sleep 300"])
    attached.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    attached.arguments = ["-q", "/dev/null", tmux, "attach", "-t", "b"]
    attached.standardInput = FileHandle.nullDevice
    attached.standardOutput = FileHandle.nullDevice
    try attached.run()
    var client = ""
    for _ in 0..<50 where client.isEmpty {
        usleep(100_000)
        client = try ProcessScanner.run(tmux, ["list-clients", "-F", "#{client_pid}"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let pane = try #require(Int32(ProcessScanner.run(tmux, ["list-panes", "-t", "a:0", "-F", "#{pane_pid}"]).trimmingCharacters(in: .whitespacesAndNewlines)))

    let pid = try TerminalWindow.focusTmuxPane(holding: [999, pane], cli: tmux)

    #expect(String(pid) == client)
    #expect(try ProcessScanner.run(tmux, ["list-clients", "-F", "#{session_name}:#{window_index}"]) == "a:0\n")
    #expect(throws: TerminalWindow.RevealError.self) { try TerminalWindow.focusTmuxPane(holding: [5], cli: tmux) }
}

@Test func selectsTheScreenWindowAndFindsItsClient() throws {
    let screen = "/usr/bin/screen"
    let folder = "/tmp/pb-screen-\(getpid())"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    setenv("SCREENDIR", folder, 1)
    let attached = Process()
    defer {
        _ = try? ProcessScanner.run(screen, ["-S", "pbt", "-X", "quit"])
        attached.terminate()
        unsetenv("SCREENDIR")
        try? FileManager.default.removeItem(atPath: folder)
    }
    // Apple's own binaries hide their environment, where screen writes the window number.
    let sleeper = folder + "/sleeper"
    let compile = Process()
    compile.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
    compile.arguments = ["-x", "c", "-", "-o", sleeper]
    let source = Pipe()
    compile.standardInput = source
    try compile.run()
    source.fileHandleForWriting.write(Data("#include <unistd.h>\nint main(void) { for (;;) pause(); }".utf8))
    try source.fileHandleForWriting.close()
    compile.waitUntilExit()
    try #require(compile.terminationStatus == 0)

    _ = try ProcessScanner.run(screen, ["-dmS", "pbt", "/bin/sh", "-c", "echo WIN-ZERO; exec /bin/sleep 600"])
    attached.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    attached.arguments = ["-q", "/dev/null", screen, "-r", "pbt"]
    attached.standardInput = FileHandle.nullDevice
    attached.standardOutput = FileHandle.nullDevice
    try attached.run()
    usleep(500_000)
    _ = try ProcessScanner.run(screen, ["-S", "pbt", "-X", "screen", "/bin/sh", "-c", "echo WIN-ONE; exec " + sleeper])
    var pid: Int32?
    for _ in 0..<50 where pid == nil {
        usleep(100_000)
        pid = Int32(try ProcessScanner.run("/usr/bin/pgrep", ["-x", "sleeper"], okStatuses: [0, 1]).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let chain = ProcessScanner.lineage(of: try #require(pid))
    _ = try ProcessScanner.run(screen, ["-S", "pbt", "-X", "select", "0"])

    try TerminalWindow.selectScreenWindow(of: chain, cli: screen)

    let shown = folder + "/shown"
    _ = try ProcessScanner.run(screen, ["-S", "pbt", "-X", "hardcopy", shown])
    usleep(300_000)
    #expect(try String(contentsOfFile: shown, encoding: .utf8).contains("WIN-ONE"))
    let client = try TerminalWindow.screenClient(of: try #require(chain.last), cli: screen)
    #expect(ProcessScanner.parentPid(of: client) == attached.processIdentifier)
}

@Test func findsANewerMainOnlyInACleanCloneOnMain() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("updater-\(getpid())").path
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: root) }
    @discardableResult
    func git(_ folder: String, _ arguments: String...) throws -> String {
        try ProcessScanner.run("/usr/bin/git", ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try git(root, "init", "--quiet", "--bare", "-b", "main", "origin.git")
    try git(root, "clone", "--quiet", "origin.git", "mine")
    try git(root, "clone", "--quiet", "origin.git", "theirs")
    let mine = root + "/mine", theirs = root + "/theirs"
    try "one".write(toFile: mine + "/file", atomically: true, encoding: .utf8)
    try git(mine, "add", "file")
    try git(mine, "commit", "--quiet", "-m", "one")
    try git(mine, "push", "--quiet", "origin", "main")
    let built = try git(mine, "rev-parse", "HEAD")
    #expect(try Updater.newerCommit(in: mine, than: built) == nil)

    try git(theirs, "pull", "--quiet", "origin", "main")
    try git(theirs, "commit", "--quiet", "--allow-empty", "-m", "two")
    try git(theirs, "push", "--quiet", "origin", "main")
    let latest = try git(theirs, "rev-parse", "HEAD")
    #expect(try Updater.newerCommit(in: mine, than: built) == latest)

    try "edited".write(toFile: mine + "/file", atomically: true, encoding: .utf8)
    #expect(try Updater.newerCommit(in: mine, than: built) == nil)
    try git(mine, "checkout", "--quiet", "file")
    try git(mine, "commit", "--quiet", "--allow-empty", "-m", "local")
    #expect(try Updater.newerCommit(in: mine, than: built) == nil)
    try git(mine, "reset", "--quiet", "--hard", built)
    try git(mine, "checkout", "--quiet", "-b", "feature")
    #expect(try Updater.newerCommit(in: mine, than: built) == nil)
}
