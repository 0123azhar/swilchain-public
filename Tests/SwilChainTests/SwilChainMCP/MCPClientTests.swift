// MCPClient: concurrent calls matched by id; a late reply never answers the next request. tools/list pages are followed to the
// end; a failed initialize stops the server.
#if os(macOS)  // these start programs or use the file tools, which iOS does not have
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@testable @_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class MCPClientTests: Base {
    func testMCPMatchesConcurrentCallsAndIgnoresLateReplies() async throws {
        // A local stdio peer replies late once. Its response must never satisfy the following request.
        let peer = """
        import json, sys
        late = None
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' not in m: continue
            if m['method'] == 'slow':
                late = m
                continue
            if late:
                print(json.dumps({'id': late['id'], 'result': late['method']}), flush=True)
                late = None
            print(json.dumps({'id': m['id'], 'result': m['method']}), flush=True)
        """
        let client = MCPClient("local", client: "test") { ("/usr/bin/python3", ["-u", "-c", peer], nil) }
        do {
            _ = try await client.request("slow", timeout: 0.03)
            XCTFail("expected timeout")
        } catch { XCTAssertTrue(String(describing: error).contains("did not answer slow")) }
        async let one = client.request("one"), two = client.request("two")
        let replies = try await (one, two)
        XCTAssertEqual(replies.0.s, "one")
        XCTAssertEqual(replies.1.s, "two")
    }

    // `Process` decomposed them, so a file server got its folder in another spelling than the paths that it was then asked for.
    func testAServerGetsItsArgumentsAsTheyWereWritten() async throws {
        let peer = """
        import json, sys
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': sys.argv[1].encode().hex()}), flush=True)
        """
        let folder = "/Dokumente/Größe"
        let client = MCPClient("local", client: "test") { ("/usr/bin/python3", ["-u", "-c", peer, folder], nil) }
        let got = try await client.request("argument")
        XCTAssertEqual(got.s, folder.utf8.map { String(format: "%02x", $0) }.joined())
    }

    /// A peer that answers each request with its process id. It ignores the end of its input, as a server that waits for something else does.
    private static let staying = """
    import json, os, sys, time
    for line in sys.stdin:
        m = json.loads(line)
        if 'id' in m: print(json.dumps({'id': m['id'], 'result': os.getpid()}), flush=True)
    time.sleep(60)
    """
    private func staying() -> MCPClient { MCPClient("local", client: "test") { ("/usr/bin/python3", ["-u", "-c", Self.staying], nil) } }
    private func ends(_ pid: Int) async throws -> Bool {
        for _ in 0..<200 where kill(Int32(pid), 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        return kill(Int32(pid), 0) != 0
    }

    func testCloseEndsTheServerAndTheNextRequestStartsAnother() async throws {
        let client = staying(), first = try await client.request("pid").int
        await client.reset()
        let same = try await client.request("pid").int
        XCTAssertEqual(first, same, "reset keeps the server")
        await client.close()
        let gone = try await ends(first)
        XCTAssertTrue(gone)
        let second = try await client.request("pid").int
        XCTAssertNotEqual(second, first)
        await client.close()
        await client.close()                                                  // nothing left to end
    }

    /// A client that nobody holds any more cannot be asked again, so its server would run until the host ends.
    func testAServerEndsWithItsClient() async throws {
        var client: MCPClient? = staying()
        let pid = try await client!.request("pid").int
        XCTAssertEqual(kill(Int32(pid), 0), 0)
        client = nil
        let gone = try await ends(pid)
        XCTAssertTrue(gone)
    }

    /// A transport serving `pages` by cursor ("" for the first), recording each tools/list request's params.
    static func paged(_ pages: Locked<[String: JSON]>, _ seen: Locked<[JSON]>) -> MCPClient.Transport {
        { msg in
            seen.withValue { $0.append(msg["params"]) }
            return ["jsonrpc": "2.0", "id": msg["id"], "result": pages.v[msg["params"]["cursor"].s] ?? [:]]
        }
    }

    func testToolListingFollowsCursorsAndCachesTheCompleteList() async throws {
        let pages = Locked<[String: JSON]>(["": ["tools": [["name": "a"]], "nextCursor": "c1"], "c1": ["tools": [["name": "b"]]]])
        let seen = Locked<[JSON]>([])
        let client = MCPClient("paged", client: "test") { throw SwilError.value("no process") }
        await client.setTransport(Self.paged(pages, seen))
        let first = try await client.remoteTools().map(\.name), again = try await client.remoteTools().map(\.name)
        XCTAssertEqual(first, ["a", "b"])
        XCTAssertEqual(again, ["a", "b"])
        XCTAssertEqual(seen.v, [[:], ["cursor": "c1"]])                       // the second listing came from the cache
        // One page and an empty nextCursor both end the listing.
        pages.v = ["": ["tools": [["name": "only"]], "nextCursor": ""]]
        await client.reset()
        let single = try await client.remoteTools().map(\.name)
        XCTAssertEqual(single, ["only"])
    }

    func testARepeatedCursorFailsTheListingAndCachesNothing() async throws {
        let pages = Locked<[String: JSON]>(["": ["tools": [["name": "a"]], "nextCursor": "c1"], "c1": ["tools": [["name": "b"]], "nextCursor": "c1"]])
        let seen = Locked<[JSON]>([])
        let client = MCPClient("paged", client: "test") { throw SwilError.value("no process") }
        await client.setTransport(Self.paged(pages, seen))
        do {
            _ = try await client.remoteTools()
            XCTFail("listed a looping cursor")
        } catch { XCTAssertEqual("\(error)", "paged repeated tools/list cursor c1") }
        XCTAssertEqual(seen.v.count, 2)
        pages.v["c1"] = ["tools": [["name": "b"]]]
        let fixed = try await client.remoteTools().map(\.name)
        XCTAssertEqual(fixed, ["a", "b"])
        XCTAssertEqual(seen.v.count, 4)                                       // started again from the first page
    }

    func testAPageWithoutAToolsListFailsTheListingAndCachesNothing() async throws {
        let pages = Locked<[String: JSON]>(["": ["tools": [["name": "a"]], "nextCursor": "two"], "two": [:]])
        let seen = Locked<[JSON]>([])
        let client = MCPClient("paged", client: "test") { throw SwilError.value("no process") }
        await client.setTransport(Self.paged(pages, seen))
        do {
            _ = try await client.tools()
            XCTFail("listed a page without tools")
        } catch { XCTAssertEqual("\(error)", "paged answered tools/list without a tools list") }
        pages.v["two"] = ["tools": [["name": "b"]]]
        let all = try await client.remoteTools().map(\.name)
        XCTAssertEqual(all, ["a", "b"])
        pages.v = ["": ["tools": []]]                                        // an empty tools list is a valid listing
        await client.reset()
        let none = try await client.remoteTools().map(\.name)
        XCTAssertEqual(none, [])
    }

    /// A stdio server numbered by $SERVER that appends each message it receives ("<method> [cursor]") to $LOG/server-<n>.log.
    /// Page one is s<n>-first with cursor c<n>; any cursor, its own or not, gets s<n>-last.
    static let cursorPeer = """
    import json, os, sys
    n = os.environ['SERVER']
    log = open(os.path.join(os.environ['LOG'], 'server-' + n + '.log'), 'a', buffering=1)
    for line in sys.stdin:
        m = json.loads(line)
        c = (m.get('params') or {}).get('cursor')
        log.write(m['method'] + (' ' + c if c else '') + '\\n')
        if 'id' not in m: continue
        if m['method'] == 'initialize': r = {'protocolVersion': '2025-06-18'}
        elif c is None: r = {'tools': [{'name': 's' + n + '-first'}], 'nextCursor': 'c' + n}
        else: r = {'tools': [{'name': 's' + n + '-last'}]}
        print(json.dumps({'jsonrpc': '2.0', 'id': m['id'], 'result': r}), flush=True)
    """

    func testAServerThatStopsAfterItsCursorWasCheckedIsReplacedFromPageOne() async throws {
        // Server 1 answers page one, then stops after the client checked its session for cursor c1 and before c1 is sent.
        let launches = Locked(0), stopped = Locked(false), dir = tmp
        let client = MCPClient("local", client: "test") {
            launches.withValue { $0 += 1 }
            return ("/usr/bin/python3", ["-u", "-c", Self.cursorPeer], ["SERVER": "\(launches.v)", "LOG": dir])
        }
        await client.setBeforeCursorPage { server in
            guard let server, !stopped.v else { return }
            stopped.v = true
            server.terminate()
            server.waitUntilExit()                                           // a start() from here on launches server 2
        }
        let names = try await client.remoteTools().map(\.name)
        func received(_ n: Int) -> [String] {
            ((try? String(contentsOfFile: "\(dir)/server-\(n).log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        XCTAssertEqual(received(1), ["initialize", "notifications/initialized", "tools/list"])
        XCTAssertEqual(received(2), ["initialize", "notifications/initialized", "tools/list", "tools/list c2"])
        XCTAssertEqual(names, ["s2-first", "s2-last"])
        XCTAssertEqual(launches.v, 2)
    }

    func testAFailedInitializeStopsTheServerAndTheNextRequestStartsAgain() async throws {
        // The first server refuses initialize and stays running. Every server sends a request of its own that reuses the client's id
        // before the reply.
        let peer = """
        import json, os, sys
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' not in m: continue
            if m['method'] == 'initialize' and os.environ.get('FAIL'):
                print(json.dumps({'id': m['id'], 'error': {'code': -32603, 'message': 'no init %d' % os.getpid()}}), flush=True)
                continue
            print(json.dumps({'id': m['id'], 'method': 'ping'}), flush=True)
            print(json.dumps({'id': m['id'], 'result': m['method']}), flush=True)
        """
        let launches = Locked(0)
        let client = MCPClient("local", client: "test") {
            launches.withValue { $0 += 1 }
            return ("/usr/bin/python3", ["-u", "-c", peer], launches.v == 1 ? ["FAIL": "1"] : nil)
        }
        var message = ""
        do {
            _ = try await client.request("one", timeout: 5)
            XCTFail("used a server that refused initialize")
        } catch { message = "\(error)" }
        XCTAssertTrue(message.hasPrefix("local: no init "), message)
        let pid = try XCTUnwrap(Int32(message.split(separator: " ").last ?? ""))
        let deadline = Date().addingTimeInterval(5)
        while Self.alive(pid), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(Self.alive(pid), "the server that failed initialize is still running")
        let reply = try await client.request("one", timeout: 5)
        XCTAssertEqual(reply.s, "one")
        XCTAssertEqual(launches.v, 2)
    }

    // The first server closes its input before it answers initialize, so the client's next message has no reader. That write raised an
    // Objective-C exception nobody could catch, and the host ended with it.
    func testAServerThatStopsReadingFailsTheRequestNotTheHost() async throws {
        let peer = """
        import json, os, sys, time
        line = sys.stdin.readline()
        if os.environ.get('DEAF'): os.close(0)
        print(json.dumps({'id': json.loads(line)['id'], 'result': {}}), flush=True)
        if os.environ.get('DEAF'): time.sleep(30)
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': m['method']}), flush=True)
        """
        let launches = Locked(0)
        let client = MCPClient("local", client: "test") {
            launches.withValue { $0 += 1 }
            return ("/usr/bin/python3", ["-u", "-c", peer], launches.v == 1 ? ["DEAF": "1"] : nil)
        }
        do {
            _ = try await client.request("one", timeout: 5)
            XCTFail("used a server that does not read")
        } catch { XCTAssertEqual("\(error)", "local's MCP server stopped") }
        let reply = try await client.request("one", timeout: 5)
        XCTAssertEqual(reply.s, "one")
        XCTAssertEqual(launches.v, 2)
    }

    // Such a server passed for a running one, so every later request failed until the host restarted.
    func testAServerThatClosesAPipeButRunsOnIsReplaced() async throws {
        let peer = """
        import json, os, sys, time
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': m['method']}), flush=True)
            if m['method'] == 'last' and os.environ.get('CLOSE'):
                os.close(int(os.environ['CLOSE']))
                time.sleep(30)
        """
        for pipe in ["0", "1"] {                                        // it reads no more, or it answers no more
            let launches = Locked(0)
            let client = MCPClient("local", client: "test") {
                launches.withValue { $0 += 1 }
                return ("/usr/bin/python3", ["-u", "-c", peer], launches.v == 1 ? ["CLOSE": pipe] : nil)
            }
            let last = try await client.request("last", timeout: 5)
            XCTAssertEqual(last.s, "last", pipe)
            try await Task.sleep(for: .milliseconds(200))               // it closes the pipe right after that answer
            do {
                _ = try await client.request("one", timeout: 5)
                XCTFail("used a server that has closed pipe \(pipe)")
            } catch { XCTAssertEqual("\(error)", "local's MCP server stopped", pipe) }
            let reply = try await client.request("two", timeout: 5)
            XCTAssertEqual(reply.s, "two", pipe)
            XCTAssertEqual(launches.v, 2, pipe)
        }
    }

    // The timeout covered the wait for the answer only. A server that hangs reads nothing, so a request that did not fit in the pipe
    // (64 KB) waited for as long as the server ran, and every other request to it waited, too.
    func testARequestEndsAtItsTimeoutWhenTheServerReadsNothing() async throws {
        let peer = """
        import json, os, sys, time
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': os.getpid()}), flush=True)
            if m['method'] == 'hang': time.sleep(30)
        """
        let launches = Locked(0)
        let client = MCPClient("local", client: "test") {
            launches.withValue { $0 += 1 }
            return ("/usr/bin/python3", ["-u", "-c", peer], nil)
        }
        let server = Int32(try await client.request("hang", timeout: 10).int), start = now()
        do {
            _ = try await client.request("write", ["text": J(String(repeating: "x", count: 300_000))], timeout: 1)
            XCTFail("a server that reads nothing answered")
        } catch { XCTAssertEqual("\(error)", "local did not answer write within 1s") }
        XCTAssertLessThan(now() - start, 10)
        let next = try await client.request("next", timeout: 10)          // it got half a message, so it is not asked again
        XCTAssertEqual(launches.v, 2)
        XCTAssertNotEqual(Int32(next.int), server)
        while Self.alive(server), now() < start + 20 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(Self.alive(server), "the server that hung is still running")
    }

    // It got one SIGTERM. A server that handles the signal in the loop that hangs, or one behind a wrapper such as npx, ran on for good.
    func testAServerThatDoesNotListenToSIGTERMIsStoppedWithItsWrapper() async throws {
        let peer = """
        import json, os, signal, sys, time
        signal.signal(signal.SIGTERM, lambda *a: None)
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': os.getpid()}), flush=True)
            if m['method'] == 'hang':
                while True: time.sleep(1)
        """
        let file = NSTemporaryDirectory() + "peer-\(UUID().uuidString).py"
        try peer.write(toFile: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: file) }
        let client = MCPClient("local", client: "test") { ("/bin/sh", ["-c", "/usr/bin/python3 -u '\(file)'; true"], nil) }
        let server = Int32(try await client.request("hang", timeout: 10).int), start = now()
        defer { kill(server, SIGKILL) }
        do {
            _ = try await client.request("write", ["text": J(String(repeating: "x", count: 300_000))], timeout: 1)
            XCTFail("a server that reads nothing answered")
        } catch { XCTAssertEqual("\(error)", "local did not answer write within 1s") }
        XCTAssertLessThan(now() - start, 5, "the caller waited for the server to end")
        while Self.alive(server), now() < start + 20 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(Self.alive(server), "the server that hung is still running")
    }

    // Everything that had arrived of a line was searched again with each piece of it: an answer of 5 MB took 3 s, one of 20 MB 46 s.
    func testALongAnswerTakesTimeInProportion() async throws {
        let peer = """
        import json, sys
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' in m: print(json.dumps({'id': m['id'], 'result': 'x' * m['params'].get('size', 0)}), flush=True)
        """
        let client = MCPClient("local", client: "test") { ("/usr/bin/python3", ["-u", "-c", peer], nil) }
        _ = try await client.request("small", timeout: 10)
        let start = now(), reply = try await client.request("large", ["size": 16_000_000], timeout: 120)
        XCTAssertEqual(reply.s.utf8.count, 16_000_000)
        XCTAssertLessThan(now() - start, 12)
    }

    /// Whether `pid` is a live process (a zombie counts as gone).
    static func alive(_ pid: Int32) -> Bool {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat != SZOMB
    }
}
#endif
