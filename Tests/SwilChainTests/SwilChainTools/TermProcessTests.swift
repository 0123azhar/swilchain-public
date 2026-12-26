// AgentTerm and Pty: the working folder, output limits, cancellation before and during a command, stop and concurrent reads.
#if os(macOS)  // these start programs or use the file tools, which iOS does not have
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainTools
import XCTest

final class TermProcessTests: Base {
    private var unsandboxed: Sandbox { Sandbox { SandboxPolicy(enabled: false) } }

    /// Polls until `path` exists (the command's "entered" signal) or 10 s pass.
    private func waitFor(_ path: String) async throws {
        let end = now() + 10
        while !Files.exists(path), now() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(Files.exists(path), "the command never started")
    }

    // A missing folder made the child's chdir fail silently, so the command ran in the host's own working folder.
    func testMissingRootStartsNoCommand() async {
        let missing = Files.join(tmp, "missing")
        let reply = await AgentTerm(root: missing, sandbox: unsandboxed).run("pwd")
        XCTAssertEqual(reply, "FAIL: could not start a terminal")
        XCTAssertNil(Pty(["/bin/zsh", "-c", "pwd"], cwd: missing, env: [:], cols: 80, rows: 24))
    }

    // `lines` is "the last lines": at the minimum of 5 the reply showed the first 5 lines and none of the end.
    func testShortOutputLimitKeepsTheLastLines() async {
        let term = AgentTerm(root: tmp, sandbox: unsandboxed)
        let five = await term.run("seq 1 30", lines: 5)
        XCTAssertEqual(five, "OK: exit 0\n… 25 lines omitted …\n26\n27\n28\n29\n30")
        let ten = await term.run("seq 1 30", lines: 10)
        XCTAssertEqual(ten, "OK: exit 0\n1\n2\n3\n4\n5\n… 20 lines omitted …\n26\n27\n28\n29\n30")
    }

    // Once the 20,000-line scrollback was full, each new line shifted the rows under the read mark, so new output was skipped.
    func testOutputAfterTheScrollbackLimitIsStillRead() async {
        for n in [100, 20_100] {
            let term = AgentTerm(root: tmp, sandbox: unsandboxed)
            var seen = await term.run("seq 1 \(n); echo READY; read x; echo after-one", wait: 0.5, lines: 10)
            let end = now() + 30
            while !seen.contains("READY"), now() < end { seen = await term.read(1, wait: 0.5, lines: 10) }
            XCTAssertTrue(seen.contains("READY"), "n=\(n): \(seen.suffix(200))")
            let after = await term.write(1, "\n", wait: 10)
            XCTAssertEqual(after, "OK: exit 0\n\nafter-one", "n=\(n)")
        }
    }

    // The screen is 200 columns wide, and a secret was looked for in each of its rows alone: the rest of a long token came on the next ones.
    func testASecretThatGoesOnInTheNextRowIsHidden() async {
        let term = AgentTerm(root: tmp, sandbox: unsandboxed), token = String(repeating: "aB3", count: 200)
        let shown = await term.run("printf 'before\\nAuthorization: Bearer %s;\\nafter\\n' \(token)")
        XCTAssertEqual(shown, "OK: exit 0\nbefore\nAuthorization: <redacted>;\nafter")
        let key = "-----BEGIN PRIVATE KEY-----\\n" + String(repeating: String(repeating: "MIIEvQIB", count: 8) + "\\n", count: 30) + "-----END PRIVATE KEY-----"
        let end = await term.run("seq 1 9; printf '\(key)\\nlast\\n'", lines: 10)              // the key's first line is among those left out
        XCTAssertEqual(end, "OK: exit 0\n1\n2\n3\n4\n5\n… 1 lines omitted …\n7\n8\n9\n<redacted>\nlast")
        let long = String(repeating: "word ", count: 90)                                     // a long line without a secret keeps its rows
        let rows = await term.run("echo '\(long)'")
        XCTAssertEqual(rows, "OK: exit 0\n" + [200, 200, 50].map { String(repeating: "word ", count: $0 / 5).trimmed }.joined(separator: "\n"))
    }

    func testScreenCountsRowsDroppedFromTheScrollback() {
        let screen = TermScreen(cols: 10, rows: 2)
        screen.maxScrollback = 3
        screen.feed(Array("1\r\n2\r\n3\r\n4\r\n5\r\n6".utf8))
        XCTAssertEqual([screen.scrollback.count, screen.dropped], [3, 1])
        screen.feed(Array("\u{1B}[3J".utf8))
        XCTAssertEqual([screen.scrollback.count, screen.dropped], [0, 4])
    }

    // Cancelled before the launch: no command and no session. Cancelled while it runs: the wait ends at once and the command
    // stays a session until stopped (the documented behaviour of a command that outlives its wait).
    func testCancellationBeforeAndDuringACommand() async throws {
        let term = AgentTerm(root: tmp, sandbox: unsandboxed)
        let before = Task { () -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            return await term.run("touch began; sleep 30", wait: 10)
        }
        let early = await before.value
        XCTAssertEqual(early, "FAIL: cancelled; the command was not started")
        let none = await term.list()
        XCTAssertEqual(none, "OK: no sessions running")                      // and no session id was used

        let during = Task { await term.run("echo $$ > began; sleep 30", wait: 60) }
        try await waitFor(Files.join(tmp, "began"))
        let pid = try XCTUnwrap(Int32(try String(contentsOfFile: Files.join(tmp, "began"), encoding: .utf8).trimmed))
        let t0 = now()
        during.cancel()
        let reply = await during.value
        XCTAssertLessThan(now() - t0, 5)
        XCTAssertTrue(reply.hasPrefix("OK: still running as session 1 after "), reply)
        let stopped = await term.stop(1)
        XCTAssertEqual(stopped, "OK: stopped session 1")
        let again = await term.stop(1)
        XCTAssertEqual(again, "FAIL: no session 1 (none are running)")
        XCTAssertEqual(kill(pid, 0), -1, "the stopped command \(pid) is still alive")
    }

    // Once a command has closed its terminal there is no output left to read. The reader then waited for the command to exit, and never
    // looked at the stop again: `term_stop` answered "stopped" and the command ran on.
    func testStopEndsACommandThatLetGoOfItsTerminal() async throws {
        let term = AgentTerm(root: tmp, sandbox: unsandboxed)
        _ = await term.run("exec </dev/null >/dev/null 2>&1; echo $$ > began; exec sleep 30", wait: 0)
        try await waitFor(Files.join(tmp, "began"))
        let pid = try XCTUnwrap(Int32(try String(contentsOfFile: Files.join(tmp, "began"), encoding: .utf8).trimmed))
        try await Task.sleep(for: .milliseconds(300))                         // the reader has seen the end of the output
        let stopped = await term.stop(1)
        XCTAssertEqual(stopped, "OK: stopped session 1")
        if kill(pid, 0) == 0 {
            XCTFail("the stopped command \(pid) is still alive")
            kill(pid, SIGKILL)
        }
        // One that exits by itself still reports its own exit code.
        let own = await term.run("exec </dev/null >/dev/null 2>&1; sleep 0.3; exit 7", wait: 10)
        XCTAssertEqual(own, "FAIL: exit 7")
    }

    // A script's background job starts with SIGINT ignored, and `Sh` makes the whole host ignore SIGPIPE. Commands inherited both: ctrl-c
    // did nothing, and a writer whose reader had gone reported a broken pipe.
    func testCommandsDoNotInheritSignalsTheHostIgnores() async throws {
        let before = [SIGINT, SIGPIPE].map { ($0, signal($0, SIG_IGN)) }
        defer { for (number, handler) in before { signal(number, handler) } }
        let term = AgentTerm(root: tmp, sandbox: unsandboxed)
        _ = await term.run("touch began; sleep 30", wait: 0)
        try await waitFor(Files.join(tmp, "began"))
        let interrupted = await term.write(1, "", key: "ctrl-c", wait: 10)
        XCTAssertEqual(interrupted, "FAIL: exit 130\n^C")
        let piped = await term.run("yes | head -1")
        XCTAssertEqual(piped, "OK: exit 0\ny")
    }

    // The launch returned before the command had its terminal, so a ctrl-c written at once reached nobody and the command ran on.
    func testCtrlCWrittenRightAfterTheLaunchEndsTheCommand() async throws {
        for launch in 1...20 {
            let exited = expectation(description: "launch \(launch)"), code = Locked<Int32?>(nil)
            let pty = try XCTUnwrap(Pty(["/bin/sleep", "30"], cwd: tmp, env: [:], cols: 80, rows: 24, onExit: { code.v = $0; exited.fulfill() }))
            defer { pty.close() }
            pty.write([3])
            await fulfillment(of: [exited], timeout: 5)
            guard code.v == 130 else { return XCTFail("launch \(launch): exit \(code.v.map(String.init) ?? "none")") }
        }
    }

    // Two reads waiting on one session both saw its exit, and both wrote the exit line to the host's log.
    func testConcurrentReadsAtExitLogTheExitOnce() async {
        let lines = Locked<[String]>([])
        let term = AgentTerm(root: tmp, sandbox: unsandboxed, log: { lines.v.append($0) })
        let started = await term.run("sleep 1; echo done", wait: 0)
        XCTAssertTrue(started.hasPrefix("OK: still running as session 1"), started)
        async let a = term.read(1, wait: 10)
        async let b = term.read(1, wait: 10)
        let replies = await [a, b]
        XCTAssertEqual(replies.filter { $0 == "OK: exit 0\ndone" }.count, 1, "\(replies)")
        XCTAssertEqual(lines.v.filter { $0.hasPrefix("🖥 exit") }.count, 1, "\(lines.v)")
    }
}
#endif
