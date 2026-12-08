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
