// Sh.run: exit status, both pipes drained, timeout, cancellation, large output, child reaped on return.
#if os(macOS)  // these start programs or use the file tools, which iOS does not have
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest

final class ShTests: Base {
    func testExitStatusAndBothStreams() {
        let r = Sh.run(["/bin/sh", "-c", "echo out; echo err >&2; exit 3"])
        XCTAssertEqual(r.code, 3)
        XCTAssertEqual(r.out, "out\n")
        XCTAssertEqual(r.err, "err\n")
        XCTAssertTrue(Sh.run(["/usr/bin/true"]).ok)
        XCTAssertEqual(Sh.run(["no-such-binary-\(randomHex(4))"]).code, 127)
    }

    func testSignalledChildReportsNegativeSignal() {
        XCTAssertEqual(Sh.run(["/bin/sh", "-c", "kill -9 $$"]).code, -9)
    }

    func testStdinReachesTheChild() {
        XCTAssertEqual(Sh.run(["/bin/cat"], input: "hello").out, "hello")
    }

    // Process decomposed the arguments of every command: a search for "größe" looked for other bytes, and a prompt was not what was written.
    // Compared as bytes, because Swift calls both forms equal.
    func testArgumentsReachTheProgramByteByByte() {
        let hard = ["größe", "が한국 é", "it's \"quoted\" \\n $HOME `id` $(id) !! * ? ~", "line 1\nline 2\ttab\r", "", "o\u{308} in two parts",
                    "q\u{307}\u{323} marks in this order", "Привет ёж", "👩‍👩‍👧 🇩🇪", "-n", "\\303\\266", "ö'\\"]
        let r = Sh.run(["/usr/bin/printf", "[%s]"] + hard)
        XCTAssertEqual(Array(r.out.utf8), Array(hard.map { "[\($0)]" }.joined().utf8), r.out)
        guard let p = LineProc(["/bin/echo", "größe"]) else { return XCTFail("echo did not start") }
        guard case .line(let said) = p.next(timeout: 5) else { return XCTFail("echo said nothing") }
        XCTAssertEqual(Array(said.utf8), Array("größe".utf8))
        XCTAssertEqual(p.wait(timeout: 5), 0)
        // Still the program itself: its own process, exit status and error text.
        XCTAssertEqual(Sh.run(["/bin/sh", "-c", "exit $1", "größe", "3"]).code, 3)
        XCTAssertEqual(Sh.run([Files.join(tmp, "missing-ö"), "é"]).code, 127)
        // An argument whose escapes would not fit on a command line still starts.
        XCTAssertEqual(Sh.run(["/bin/echo", String(repeating: "ö", count: 110_000)]).out.count, 110_001)
    }

    /// What a command writes when a `LineProc` runs it.
    private func said(_ command: [String], _ env: [String: String]) -> String {
        guard let p = LineProc(command, env: env) else { return "did not start" }
        var lines: [String] = []
        while case .line(let l) = p.next(timeout: 5) { lines.append(l) }
        _ = p.wait(timeout: 5)
        return lines.joined(separator: "\n")
    }

    // In some languages' encodings a shell reads the end of a letter and the quote after it as one letter: what followed ran as a command.
    func testAnArgumentIsNeverACommandWhateverTheLocale() {
        let marker = Files.join(tmp, "ran"), text = "ö あ'$(touch \(marker))あ'`touch \(marker)`"
        for locale in ["en_US.UTF-8", "ja_JP.SJIS", "zh_CN.GBK", "zh_CN.GB18030", "zh_TW.Big5", "C"] {
            let command = ["/usr/bin/printf", "%s", text], env = ["PATH": "/usr/bin:/bin", "LC_ALL": locale]
            for out in [Sh.run(command, env: env).out, said(command, env)] {
                XCTAssertEqual(Array(out.utf8), Array(text.utf8), locale)
                XCTAssertFalse(Files.exists(marker), locale)
            }
        }
    }

    // macOS takes the library paths away from its own shell, which some arguments go through on their way to the program.
    func testLibraryPathsReachTheProgramWhateverItsArguments() throws {
        let program = Files.join(tmp, "env")
        try FileManager.default.copyItem(atPath: "/usr/bin/env", toPath: program)
        XCTAssertTrue(Sh.run(["/usr/bin/codesign", "-s", "-", "-f", program]).ok)              // no longer a part of the system, which gets no such path
        for name in ["plain", "größe"] {
            let command = [program, "NAME=\(name)"], env = ["PATH": "/usr/bin:/bin", "DYLD_LIBRARY_PATH": "/my libs/it's"]
            for out in [Sh.run(command, env: env).out, said(command, env)] {
                XCTAssertEqual(out.lines.filter { $0.hasPrefix("DYLD_") || $0.hasPrefix("NAME=") }.sorted(), ["DYLD_LIBRARY_PATH=/my libs/it's", "NAME=\(name)"])
            }
        }
    }

    // A zero byte ends an argument. Process raises an exception for one, and the whole app ended.
    func testAnArgumentWithAZeroByteIsAnError() {
        for argument in ["ab\0cd", "ö\0cd"] {
            let r = Sh.run(["/bin/echo", argument])
            XCTAssertEqual([r.out, r.err], ["", "/bin/echo: an argument holds a zero byte"])
            XCTAssertEqual(r.code, 127)
            XCTAssertNil(LineProc(["/bin/echo", argument]))
        }
    }

    func testLargeOutputOnBothPipesIsFullyDrained() {
        // 4 MB on each stream at once: a reader that waits for exit first would deadlock on a full pipe.
        let r = Sh.run(["/bin/sh", "-c", "head -c 4194304 /dev/zero | tr '\\0' a; head -c 4194304 /dev/zero | tr '\\0' b >&2"], timeout: 60)
        XCTAssertEqual(r.code, 0)
        XCTAssertEqual(r.out.utf8.count, 4_194_304)
        XCTAssertEqual(r.err.utf8.count, 4_194_304)
        XCTAssertTrue(r.out.utf8.allSatisfy { $0 == UInt8(ascii: "a") })
    }

    func testOutputWrittenJustBeforeExitIsKept() {
        for i in 0..<20 {
            let r = Sh.run(["/bin/sh", "-c", "printf 'line-\(i)'; printf 'tail' >&2"])
            XCTAssertEqual(r.out, "line-\(i)")
            XCTAssertEqual(r.err, "tail")
        }
    }

    func testTimeoutAppliesWhileTheChildIgnoresLargeInput() {
        let start = now()                                         // > 64 KB pipe buffer, child never reads stdin
        let r = Sh.run(["/bin/sleep", "20"], input: String(repeating: "x", count: 300_000), timeout: 1)
        XCTAssertEqual(r.code, 124)
        XCTAssertLessThan(now() - start, 10)
    }

    func testTimeoutKillsChildren() {
        let t = Date()
        let r = Sh.run(["/bin/sh", "-c", "sleep 30 & sleep 30; wait"], timeout: 1)
        XCTAssertEqual(r.code, 124)
        XCTAssertLessThan(Date().timeIntervalSince(t), 5)                              // the orphaned sleep did not hold the pipe open
    }

    /// A thread that never exits (the app's Worker) has no autorelease pool; Sh.run must not leave pipes open there.
    func testShRunDoesNotLeakPipesOnLongLivedThread() {
        func openFDs() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
        var before = 0, after = 0
        let done = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        let t = Thread {
            _ = Sh.run(["/bin/echo", "warm"])
            before = openFDs()
            for _ in 0..<40 { _ = Sh.run(["/bin/echo", "x"]); _ = Sh.run(["/bin/cat"], input: "y") }
            after = openFDs()   // read while the thread is still alive, so thread exit cannot hide a leak
            done.signal()
            finish.wait()
        }
        t.start()
        done.wait()
        finish.signal()
        XCTAssertLessThan(after - before, 10, "Sh.run leaked \(after - before) file descriptors over 80 runs")
    }

    func testTimeoutKillsTheChildAndReturns124() {
        let t = Date()
        let r = Sh.run(["/bin/sleep", "30"], timeout: 0.5)
        XCTAssertEqual(r.code, 124)
        XCTAssertLessThan(Date().timeIntervalSince(t), 10)
    }

    func testCancellationKillsTheChild() {
        let token = Sh.CancellationToken(), t = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { token.cancel() }
        let r = Sh.run(["/bin/sleep", "30"], cancellation: token)
        XCTAssertNotEqual(r.code, 0)
        XCTAssertLessThan(Date().timeIntervalSince(t), 10)
        XCTAssertTrue(Sh.run(["/bin/echo", "x"], cancellation: Sh.CancellationToken()).ok)
    }

    // An already-cancelled token still launched the command, which ran until the first 50 ms poll killed it.
    func testAlreadyCancelledRunNeverStarts() {
        let token = Sh.CancellationToken(), marker = Files.join(tmp, "began")
        token.cancel()
        let r = Sh.run(["/bin/sh", "-c", "touch \"$1\"; sleep 5", "sh", marker], cancellation: token)
        XCTAssertEqual(r.code, -9)
        usleep(200_000)
        XCTAssertFalse(Files.exists(marker), "a cancelled run started its command")
    }

    // What a command had said was lost when something that it left in the background kept its output open: `out` and `err` were empty.
    // What it left behind goes on, also when it writes later.
    func testOutputIsKeptWhenAProgramLeftInTheBackgroundHoldsThePipes() {
        let marker = Files.join(tmp, "wrote")
        let r = Sh.run(["/bin/sh", "-c", "echo out; echo err >&2; (sleep 8; echo late && echo late >&2 && touch \"$1\") &", "sh", marker])
        XCTAssertEqual([r.out, r.err], ["out\n", "err\n"])
        XCTAssertEqual(r.code, 0)
        XCTAssertFalse(Files.exists(marker), "the run waited for the program in the background")
        let end = now() + 20
        while !Files.exists(marker), now() < end { usleep(50_000) }
        XCTAssertTrue(Files.exists(marker), "writing after the run had returned ended the program in the background")
    }

    // Each run needed threads of the shared pool to read its pipes and to end it at its timeout. The pool has 64, so when as many runs
    // waited on it, none of them went on: they hung for good, whatever their timeout.
    func testMoreRunsAtOnceThanThePoolHasThreads() {
        let codes = Locked<[Int32]>([]), bytes = Locked(0), all = DispatchGroup()
        for i in 0..<80 {
            DispatchQueue.global().async(group: all) {
                let r = i % 8 == 0 ? Sh.run(["/bin/sleep", "60"], timeout: 1) : Sh.run(["/bin/sh", "-c", "head -c 200000 /dev/zero | tr '\\0' a"])
                codes.withValue { $0.append(r.code) }
                bytes.withValue { $0 += r.out.utf8.count }
            }
        }
        XCTAssertEqual(all.wait(timeout: .now() + 45), .success, "the runs hang")
        XCTAssertEqual(codes.v.sorted(), [Int32](repeating: 0, count: 70) + [Int32](repeating: 124, count: 10))
        XCTAssertEqual(bytes.v, 14_000_000)
    }

    // A command gets the usual signal handling whatever its host does, stands in a group of its own, and gets no open file of the host.
    func testACommandStartsWithTheUsualSignalsInItsOwnGroupWithoutTheHostsFiles() {
        let secret = Files.join(tmp, "secret")
        XCTAssertNoThrow(try Files.write(secret, "x"))
        let file = open(secret, O_RDONLY), fd = fcntl(file, F_DUPFD, 200)       // not close-on-exec
        defer { close(file); close(fd) }
        let done = DispatchSemaphore(value: 0), said = Locked("")
        DispatchQueue.global().async {                           // a pool thread blocks most signals, and `Sh` ignores SIGPIPE
            said.v = Sh.run(["/bin/sh", "-c", "yes | head -1; echo ${PIPESTATUS[0]}; kill -TERM $$; echo deaf"]).out
                + Sh.run(["/bin/sh", "-c", "[ \"$(ps -o pgid= -p $$ | tr -d ' ')\" = $$ ] && echo leader; ls /dev/fd | tr '\\n' ' '"]).out
            done.signal()
        }
        done.wait()
        let lines = said.v.lines
        XCTAssertEqual(Array(lines.prefix(3)), ["y", "141", "leader"])
        XCTAssertFalse((lines.last ?? "").split(separator: " ").contains("\(fd)"), "the command got the host's file \(fd): \(lines.last ?? "")")
    }

    // The program is found and started in the folder it is given; what cannot start says why.
    func testACommandThatCannotStartIs127() throws {
        XCTAssertEqual(Sh.run(["/bin/pwd"], cwd: tmp).out.trimmed, try XCTUnwrap(realpath(tmp, nil).map { String(cString: $0) }))
        let plain = Files.join(tmp, "plain.txt")
        try Files.write(plain, "text")
        for r in [Sh.run(["/bin/echo"], cwd: Files.join(tmp, "missing")), Sh.run([plain]), Sh.run([tmp])] {
            XCTAssertEqual(r.code, 127)
            XCTAssertFalse(r.err.isEmpty)
        }
    }

    // Sh.stream and LineProc never closed their pipe ends: 2 and 6 descriptors per failed launch, 1 and 2 per finished run.
    func testStreamAndLineProcClosePipesAfterFailureAndExit() {
        func openFDs() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
        let missing = Files.join(tmp, "missing")
        let cases: [(String, () -> Void)] = [
            ("Sh.stream launch failure", { XCTAssertEqual(Sh.stream(["/bin/echo"], cwd: missing, timeout: 5) { _ in }.result.code, 127) }),
            ("Sh.stream exit", { XCTAssertEqual(Sh.stream(["/bin/echo", "x"], timeout: 5) { _ in }.result.out, "x\n") }),
            ("LineProc launch failure", { XCTAssertNil(LineProc(["/bin/echo"], cwd: missing)) }),
            ("LineProc exit", {
                guard let p = LineProc(["/bin/cat"]) else { return XCTFail("cat did not start") }
                p.write("x\n"); p.closeInput()
                guard case .line("x") = p.next(timeout: 5), case .eof = p.next(timeout: 5) else { return XCTFail("cat did not echo") }
                XCTAssertEqual(p.wait(timeout: 5), 0)
            }),
        ]
        for (name, run) in cases {
            run()
            let before = openFDs()
            for _ in 0..<20 { run() }
            let end = now() + 5                                    // reader threads close their ends as they finish
            while openFDs() - before >= 10, now() < end { usleep(50_000) }
            XCTAssertLessThan(openFDs() - before, 10, "\(name) leaked \(openFDs() - before) descriptors over 20 runs")
        }
    }

    // Everything that had arrived of a line was searched again with each piece of it. A CLI sends an image that its tool has read as one
    // line, and one of 5 MB took 3 s, 20 MB 50 s.
    func testALongLineTakesTimeInProportion() throws {
        let p = try XCTUnwrap(LineProc(["/bin/sh", "-c", "echo one; head -c 24000000 /dev/zero | tr '\\0' x; echo; printf 'two\\nlast ö'"])), start = now()
        var got: [String] = []
        while case .line(let l) = p.next(timeout: 60) { got.append(l) }
        XCTAssertLessThan(now() - start, 12)
        XCTAssertEqual(got.map(\.utf8.count), [3, 24_000_000, 3, 7])
        XCTAssertEqual(got.last, "last ö")
        XCTAssertEqual(p.wait(timeout: 5), 0)
    }

    // What catches the signal and works on is killed after the wait: the program, what it started, or both. So is a program that nobody asked.
    func testWhatDoesNotEndWhenAskedIsKilledAfterTheWait() throws {
        let stay = "trap : TERM; echo $$; while :; do sleep 0.1; done"
        for (name, script, ask, code) in [("both stay", "sh -c '\(stay)' & \(stay)", true, -9), ("what it started stays", "sh -c '\(stay)' & echo $$; wait", true, -SIGTERM),
                                          ("nobody was asked", "sleep 30 & echo $!; echo $$; wait", false, -9)] {
            let p = try XCTUnwrap(LineProc(["/bin/sh", "-c", script]), name)
            var pids: [Int32] = []
            for _ in 0..<2 { if case .line(let l) = p.next(timeout: 5), let pid = Int32(l) { pids.append(pid) } }
            XCTAssertEqual(pids.count, 2, name)
            if ask { p.terminate() }
            XCTAssertEqual(p.wait(timeout: 0.3), code, name)
            let end = now() + 5
            while pids.contains(where: { kill($0, 0) == 0 }), now() < end { usleep(20_000) }
            XCTAssertEqual(pids.filter { kill($0, 0) == 0 }, [], name)
        }
    }

    func testChildIsReapedWhenRunReturns() throws {
        // A zombie still answers kill(pid, 0); a reaped pid does not.
        for _ in 0..<10 {
            let r = Sh.run(["/bin/sh", "-c", "echo $$"])
            let pid = try XCTUnwrap(Int32(r.out.trimmingCharacters(in: .whitespacesAndNewlines)))
            XCTAssertEqual(kill(pid, 0), -1, "pid \(pid) is still in the process table")
            XCTAssertEqual(errno, ESRCH)
        }
    }

    func testShortRunsDoNotPollForExit() {
        // Waiting by polling cost ~60 ms per call; a termination signal costs a few. Generous bound so load cannot flake it.
        _ = Sh.run(["/usr/bin/true"])
        let t = Date()
        for _ in 0..<25 { _ = Sh.run(["/usr/bin/true"]) }
        XCTAssertLessThan(Date().timeIntervalSince(t), 1.25)
    }
}
#endif
