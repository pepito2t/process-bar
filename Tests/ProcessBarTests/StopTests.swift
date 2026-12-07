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

    ProcessModel.killIfStillRunning(stubborn.processIdentifier)
    stubborn.waitUntilExit()

    #expect(stubborn.terminationReason == .uncaughtSignal && stubborn.terminationStatus == SIGKILL)
}
