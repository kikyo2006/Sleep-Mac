import XCTest
@testable import SleepMacCore

final class PreSleepCommandsTests: XCTestCase {
    private let custom = SleepCommand(name: "Stop server", script: "echo stop")
    private let admin = SleepCommand(name: "Root thing", script: "echo root", requiresAdmin: true)

    func testOnlyCustomCommandsWithoutAdminRun() {
        let all = DefaultCommands.all + [custom, admin]
        XCTAssertEqual(PreSleepCommands.eligible(all).map(\.name), ["Stop server"])
    }

    func testRunsEachCommandInOrderWithinTheBudget() {
        let second = SleepCommand(name: "Second", script: "echo two")
        var ran: [String] = []
        var timeouts: [TimeInterval] = []
        let lines = PreSleepCommands.run([custom, second], budget: 15) { script, timeout in
            ran.append(script)
            timeouts.append(timeout)
            return ShellResult(exitCode: 0, output: "", timedOut: false)
        }
        XCTAssertEqual(ran, ["echo stop", "echo two"])
        XCTAssertTrue(timeouts.allSatisfy { $0 > 0 && $0 <= 15 })
        XCTAssertEqual(lines, ["Stop server: exit 0", "Second: exit 0"])
    }

    func testSkipsWhatNoLongerFitsBeforeSleep() {
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        let slow = SleepCommand(name: "Slow", script: "sleep 60")
        let lines = PreSleepCommands.run([slow, custom], budget: 15, runner: { _, timeout in
            clock = clock.addingTimeInterval(timeout)   // uses up all the time it was given
            return ShellResult(exitCode: -1, output: "", timedOut: true)
        }, now: { clock })
        XCTAssertEqual(lines, ["Slow: timed out", "Stop server: skipped, no time left before sleep"])
    }

    func testNothingToRunWithOnlyDefaults() {
        var called = false
        let lines = PreSleepCommands.run(DefaultCommands.all) { _, _ in
            called = true
            return ShellResult(exitCode: 0, output: "", timedOut: false)
        }
        XCTAssertFalse(called)
        XCTAssertTrue(lines.isEmpty)
    }

    func testRealShellRunsWithinItsTimeout() {
        let lines = PreSleepCommands.run([custom], budget: 5)
        XCTAssertEqual(lines, ["Stop server: exit 0"])
    }
}
