// Cancelling the task that awaits a backend's turn: the CLI is ended, a turn that waits for its queue does not start, a retry wait and a
// simulated run stop, and nothing is remembered.
#if os(macOS)  // these start programs or use the file tools, which iOS does not have
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainAgents
import XCTest

final class BackendCancellationTests: Base {
    /// A tracer without a synchronous side, which takes a turn through the backend's async entry point.
    private struct AsyncTracer: Tracer {
        func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) async -> Int { 1 }
        func closeSpan(_ id: Int, _ end: SpanEnd) async {}
    }

    /// A stand-in for Claude Code that edits a file `seconds` after it started, and then answers with its prompt. A tool that it
    /// started has a program of its own at work.
    private func slowCLI(_ seconds: Double) throws -> String {
        let path = Files.join(tmp, "claude")
        try Files.write(path, """
        #!/bin/sh
        prompt=$(cat)
        sh -c 'sleep 30 & echo $! > "$0"; wait' '\(tmp)/tool-'"$prompt" > /dev/null 2>&1 &
        while [ ! -s '\(tmp)/tool-'"$prompt" ]; do sleep 0.02; done
        touch '\(tmp)/started-'"$prompt"
        sleep \(seconds)
        touch '\(tmp)/edited-'"$prompt"
        printf '{"type":"result","is_error":false,"result":"%s","session_id":"s"}\\n' "$prompt"
        kill $(cat '\(tmp)/tool-'"$prompt")

        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    private func appears(_ file: String, seconds: Double = 10) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if Files.exists(Files.join(tmp, file)) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Cancels `turn`, which must throw `CancellationError`, and returns the seconds that took.
    private func cancel(_ turn: Task<AgentOutput, any Error>, line: UInt = #line) async -> Double {
        let start = Date()
        turn.cancel()
        do { let out = try await turn.value; XCTFail("answered: \(out.text)", line: line) } catch { XCTAssertTrue(error is CancellationError, "\(error)", line: line) }
        return Date().timeIntervalSince(start)
    }

    func testCancellingATurnEndsItsCLI() async throws {
        let host = ProcessHost(bin: try slowCLI(3))
        for (prompt, tracer) in [("sync", NoopTracer() as any Tracer), ("async", AsyncTracer())] {
            let history = DictConversation()
            let agent = BackendAgent(name: "cli", backend: RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host),
                                     base: RunSpec(prompt: "", cwd: tmp), memory: history, tracer: tracer)
            let turn = Task { try await agent.respond(AgentInput(text: prompt, thread: "t")) }
            let started = try await appears("started-\(prompt)")
            XCTAssertTrue(started, prompt)
            let took = await cancel(turn)
            XCTAssertLessThan(took, 2.5, prompt)                              // the CLI alone would take 3 seconds
            XCTAssertEqual(try history.history("t").count, 0, prompt)
            XCTAssertEqual(history.sessions, [:], prompt)
            let tool = try XCTUnwrap(Int32(Files.read(Files.join(tmp, "tool-\(prompt)"))?.trimmed ?? "")), end = Date().addingTimeInterval(5)
            while kill(tool, 0) == 0, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNotEqual(kill(tool, 0), 0, prompt)                       // what its tool started has ended with it
        }
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(Files.exists(Files.join(tmp, "edited-sync")))              // neither went on in the background
        XCTAssertFalse(Files.exists(Files.join(tmp, "edited-async")))
    }

    /// Cancels a turn of a CLI that does `work` after it has read its prompt, once `work` has written its process id to $1, and expects that
    /// this process ends and that nothing writes $2 any more.
    private func endsWithItsTurn(_ name: String, _ work: String) async throws {
        let cli = Files.join(tmp, name), pid = Files.join(tmp, name + "-pid"), edited = Files.join(tmp, name + "-edited")
        try Files.write(cli, "#!/bin/sh\ncat > /dev/null\nset -- '\(pid)' '\(edited)'\n\(work)\nsleep 8\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
        let agent = BackendAgent(name: "cli", backend: ClaudeCodeBackend(name: "claude", host: ProcessHost(bin: cli)), base: RunSpec(prompt: "", cwd: tmp))
        let turn = Task { try await agent.respond(AgentInput(text: "go", thread: "t")) }, end = Date().addingTimeInterval(10)
        while Files.size(pid) == 0, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        let worker = try XCTUnwrap(Int32(Files.read(pid)?.trimmed ?? ""), name), took = await cancel(turn)
        XCTAssertLessThan(took, 4, name)
        XCTAssertNotEqual(kill(worker, 0), 0, "\(name) works on")
        XCTAssertFalse(Files.exists(edited), name)
    }

    // A tool can have left a program in the background, may not listen to the signal or, as an interactive shell, goes on with its next
    // command. A CLI may work on after its answer, or end before what it started.
    func testCancellingATurnEndsWhateverItsCLIHasAtWork() async throws {
        async let background: Void = endsWithItsTurn("background", #"sh -c '(sleep 6; touch "$1") > /dev/null 2>&1 & echo $! > "$0"' "$1" "$2""#)
        async let deaf: Void = endsWithItsTurn("deaf", #"sh -c 'trap "" TERM; echo $$ > "$0"; sleep 6; touch "$1"' "$1" "$2" > /dev/null 2>&1 &"#)
        async let interactive: Void = endsWithItsTurn("interactive", #"/bin/zsh -f -i -c 'echo $$ > "$0"; sleep 6; touch "$1"' "$1" "$2" > /dev/null 2>&1 &"#)
        async let answered: Void = endsWithItsTurn("answered", #"echo '{"type":"result","is_error":false,"result":"done"}'; exec > /dev/null 2>&1; echo $$ > "$1"; sleep 6; touch "$2""#)
        async let ended: Void = endsWithItsTurn("ended", #"(while kill -0 $$ 2> /dev/null; do sleep 0.05; done; sh -c 'echo $PPID' > "$1"; sleep 6; touch "$2") & exit"#)
        _ = try await (background, deaf, interactive, answered, ended)
    }

    // A program that ends its turn although it was cancelled does not complete it, and a CLI is not started for a cancelled one.
    func testACancelledTurnIsNeitherAnsweredNorStarted() async throws {
        struct Deaf: AgentBackend {
            let name = "deaf", began: Event, end: Event
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) async throws -> RunResult {
                await began.fire()
                _ = await end.wait()
                var r = RunResult(ok: true, provider: name, sessionId: "s")
                r.text = "done"
                return r
            }
        }
        let began = Event(), end = Event(), history = DictConversation()
        let agent = BackendAgent(name: "d", backend: Deaf(began: began, end: end), base: RunSpec(prompt: "", cwd: tmp), memory: history)
        let turn = Task { try await agent.respond(AgentInput(text: "go", thread: "t")) }
        let works = await began.wait()
        XCTAssertTrue(works)
        turn.cancel()
        await end.fire()
        _ = await cancel(turn)
        XCTAssertEqual(try history.history("t").count + history.sessions.count, 0)

        let marker = Files.join(tmp, "started"), cwd = tmp
        let late = Task {
            _ = await untilCancelled()
            return try CLIStream.run(["/usr/bin/touch", marker], stdin: "", cwd: cwd, timeoutS: 5, env: [:], activity: nil, isCancelled: { false }, onLine: { _ in }).why
        }
        late.cancel()
        let why = try await late.value
        XCTAssertEqual(why, "cancelled")
        XCTAssertFalse(Files.exists(marker))
    }

    // An agent runs one turn at a time. A cancelled turn that waits for its turn neither starts nor waits on.
    func testACancelledTurnInTheQueueNeitherWaitsNorStarts() async throws {
        let host = ProcessHost(bin: try slowCLI(2)), history = DictConversation()
        let agent = BackendAgent(name: "cli", backend: ClaudeCodeBackend(name: "claude", host: host), base: RunSpec(prompt: "", cwd: tmp), memory: history)
        let first = Task { try await agent.respond(AgentInput(text: "one", thread: "t")) }
        let started = try await appears("started-one")
        XCTAssertTrue(started)
        let second = Task { try await agent.respond(AgentInput(text: "two", thread: "t")) }
        try await Task.sleep(for: .milliseconds(200))
        let took = await cancel(second)
        XCTAssertLessThan(took, 1)
        let out = try await first.value
        XCTAssertEqual(out.text, "one")                                       // the turn before it is not disturbed
        XCTAssertEqual(try history.history("t").map(\.text), ["one", "one"])
        let third = try await agent.respond(AgentInput(text: "three", thread: "t"))
        XCTAssertEqual(third.text, "three")
        XCTAssertFalse(Files.exists(Files.join(tmp, "started-two")))
    }

    func testCancellingEndsARetryWaitAndASimulatedRun() async throws {
        let host = FakeHost(), waiting = Event()
        host.turns = [(jsonl([["type": "result", "is_error": true, "result": "ECONNRESET"]]), 0, "")]
        host.lines = jsonl([["type": "result", "is_error": false, "result": "second attempt"]])
        host.onSleep = { Task { await waiting.fire() }; usleep(100_000) }
        let agent = BackendAgent(name: "cli", backend: RetryingBackend(ClaudeCodeBackend(name: "claude", host: host), host: host), base: RunSpec(prompt: "", cwd: tmp))
        let turn = Task { try await agent.respond(AgentInput(text: "go", thread: "t")) }
        let waits = await waiting.wait()
        XCTAssertTrue(waits)
        _ = await cancel(turn)
        XCTAssertEqual(host.argsSeen.count, 1)

        let store = DictStore()
        try store.set("sim", ["sim": ["delay_s": 3]])
        let simulated = BackendAgent(name: "sim", backend: SimBackend(name: "sim", host: host, store: store), base: RunSpec(prompt: "", cwd: tmp))
        let run = Task { try await simulated.respond(AgentInput(text: "go", thread: "t")) }
        try await Task.sleep(for: .milliseconds(200))
        let took = await cancel(run)
        XCTAssertLessThan(took, 1)
    }
}
#endif
