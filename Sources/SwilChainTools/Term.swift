// An xterm-style screen model (TermScreen) and a pseudo-terminal child process (Pty). AgentTerm runs agent commands on them;
// a host app can draw TermScreen and send keys to Pty.
#if os(macOS)  // git, grep, a terminal and the sandbox are programs, and iOS lets no app start one
@_spi(Internal) import SwilChainCore
import Foundation
import os

@_spi(Internal) public struct TermCell: Equatable, Sendable {
    @_spi(Internal) public static let bold: UInt8 = 1, dim: UInt8 = 2, italic: UInt8 = 4, underline: UInt8 = 8, inverse: UInt8 = 16
    @_spi(Internal) public static let wideTail: UInt8 = 32          // right half of a double-width character
    @_spi(Internal) public static let strike: UInt8 = 64
    @_spi(Internal) public var ch: Character = " "
    /// 0 = default colour; 1<<24 | n = palette entry n (0-255); 2<<24 | 0xRRGGBB = direct colour.
    @_spi(Internal) public var fg: UInt32 = 0, bg: UInt32 = 0
    @_spi(Internal) public var flags: UInt8 = 0
    @_spi(Internal) public init() {}
}

/// Synchronous screen snapshots for the renderer and the PTY reader. Replies are delivered outside the screen lock.
@_spi(Internal) public final class TermScreen: Sendable {
    private let state: OSAllocatedUnfairLock<ScreenBuffer>
    @_spi(Internal) public init(cols: Int = 80, rows: Int = 24) {
        state = OSAllocatedUnfairLock(uncheckedState: ScreenBuffer(cols: cols, rows: rows))
    }
    @_spi(Internal) public var cols: Int { state.withLockUnchecked { $0.cols } }
    @_spi(Internal) public var rows: Int { state.withLockUnchecked { $0.rows } }
    @_spi(Internal) public var x: Int { state.withLockUnchecked { $0.x } }
    @_spi(Internal) public var y: Int { state.withLockUnchecked { $0.y } }
    @_spi(Internal) public var totalRows: Int { state.withLockUnchecked { $0.totalRows } }
    @_spi(Internal) public var title: String { state.withLockUnchecked { $0.title } }
    @_spi(Internal) public var text: String { state.withLockUnchecked { $0.text } }
    @_spi(Internal) public var cursorVisible: Bool { state.withLockUnchecked { $0.cursorVisible } }
    @_spi(Internal) public var appCursorKeys: Bool { state.withLockUnchecked { $0.appCursorKeys } }
    @_spi(Internal) public var bracketedPaste: Bool { state.withLockUnchecked { $0.bracketedPaste } }
    @_spi(Internal) public var altScreen: Bool { state.withLockUnchecked { $0.altScreen } }
    @_spi(Internal) public var lines: [[TermCell]] { state.withLockUnchecked { $0.lines } }
    @_spi(Internal) public var scrollback: [[TermCell]] { state.withLockUnchecked { $0.scrollback } }
    /// Rows removed from the top of the scrollback so far (by `maxScrollback` or ESC[3J): row `i` is row `i + dropped` of all output.
    @_spi(Internal) public var dropped: Int { state.withLockUnchecked { $0.dropped } }
    @_spi(Internal) public var maxScrollback: Int {
        get { state.withLockUnchecked { $0.maxScrollback } }
        set { state.withLockUnchecked { $0.maxScrollback = newValue } }
    }
    @_spi(Internal) public var onReply: (@Sendable (String) -> Void)? {
        get { state.withLockUnchecked { $0.onReply } }
        set { state.withLockUnchecked { $0.onReply = newValue } }
    }
    @_spi(Internal) public func row(_ i: Int) -> [TermCell] { state.withLockUnchecked { $0.row(i) } }
    @_spi(Internal) public func text(row i: Int, from: Int = 0, to: Int = .max) -> String {
        state.withLockUnchecked { $0.text(row: i, from: from, to: to) }
    }
    @_spi(Internal) public func resize(cols: Int, rows: Int) { state.withLockUnchecked { $0.resize(cols: cols, rows: rows) } }
    @_spi(Internal) public static func width(_ u: Unicode.Scalar) -> Int { ScreenBuffer.width(u) }
    @_spi(Internal) public func feed(_ text: String) { feed(Array(text.utf8)) }
    @_spi(Internal) public func feed(_ bytes: [UInt8]) {
        let (reply, messages) = state.withLockUnchecked { screen in
            screen.feed(bytes)
            let messages = screen.replies
            screen.replies.removeAll()
            return (screen.onReply, messages)
        }
        for message in messages { reply?(message) }
    }
}

/// Parser state is confined to its owning screen.
private final class ScreenBuffer {
    var replies: [String] = []
    private(set) var cols: Int, rows: Int
    private(set) var lines: [[TermCell]]              // the visible grid, rows × cols
    private(set) var scrollback: [[TermCell]] = []
    var maxScrollback = 5000
    private(set) var dropped = 0
    private(set) var x = 0, y = 0
    private(set) var title = ""
    private(set) var cursorVisible = true, appCursorKeys = false, bracketedPaste = false, altScreen = false
    /// Answers the terminal owes the child (cursor position, device attributes): write them to the pty.
    var onReply: (@Sendable (String) -> Void)?

    private var pen = TermCell()
    private var top = 0, bottom: Int
    private var wrapPending = false, autowrap = true, insertMode = false
    private var saved: (x: Int, y: Int, pen: TermCell) = (0, 0, TermCell())
    private var mainLines: [[TermCell]]?, mainCursor = (0, 0)
    private var lastChar: Unicode.Scalar?

    private enum State { case ground, esc, skip1, csi, osc, oscEsc, str, strEsc }
    private var state = State.ground
    private var params: [Int] = [], colon: [Bool] = [], cur = -1, sepColon = false, prefix: UInt8 = 0, inter: UInt8 = 0
    private var oscBuf = ""
    private var utfNeed = 0, utfAcc: UInt32 = 0

    init(cols: Int = 80, rows: Int = 24) {
        self.cols = max(2, cols); self.rows = max(1, rows)
        bottom = self.rows - 1
        lines = Array(repeating: Array(repeating: TermCell(), count: self.cols), count: self.rows)
    }

    // MARK: Reading

    /// Scrollback and grid as one list: row 0 is the oldest scrollback line.
    var totalRows: Int { scrollback.count + rows }
    func row(_ i: Int) -> [TermCell] {
        i < scrollback.count ? scrollback[i] : (i < totalRows ? lines[i - scrollback.count] : [])
    }
    func text(row i: Int, from: Int = 0, to: Int = .max) -> String {
        let r = row(i)
        guard from < r.count else { return "" }
        var s = ""
        for c in r[from..<min(r.count, max(from, to))] where c.flags & TermCell.wideTail == 0 { s.append(c.ch) }
        while s.last == " " { s.removeLast() }
        return s
    }
    /// The grid as text, trailing blank lines dropped.
    var text: String {
        var out = (scrollback.count..<totalRows).map { text(row: $0) }
        while out.last == "" { out.removeLast() }
        return out.joined(separator: "\n")
    }

    // MARK: Size

    func resize(cols nc: Int, rows nr: Int) {
        let nc = max(2, nc), nr = max(1, nr)
        guard nc != cols || nr != rows else { return }
        func fit(_ l: [TermCell]) -> [TermCell] { l.count >= nc ? Array(l[0..<nc]) : l + Array(repeating: TermCell(), count: nc - l.count) }
        lines = lines.map(fit)
        mainLines = mainLines?.map(fit)
        while lines.count > nr {
            if y >= nr || lines.count - 1 == y {              // keep the cursor's line: drop from the top
                let l = lines.removeFirst()
                if !altScreen { pushScrollback(l) }
                y = max(0, y - 1)
            } else { lines.removeLast() }
        }
        while lines.count < nr { lines.append(Array(repeating: TermCell(), count: nc)) }
        if var m = mainLines {
            while m.count > nr { m.removeFirst() }
            while m.count < nr { m.append(Array(repeating: TermCell(), count: nc)) }
            mainLines = m
            mainCursor = (min(mainCursor.0, nc - 1), min(mainCursor.1, nr - 1))
        }
        cols = nc; rows = nr; top = 0; bottom = nr - 1
        x = min(x, nc - 1); y = min(y, nr - 1); wrapPending = false
    }

    // MARK: Input

    func feed(_ text: String) { feed(Array(text.utf8)) }

    func feed(_ bytes: [UInt8]) {
        for b in bytes {
            if utfNeed > 0 {
                if b & 0xC0 == 0x80 {
                    utfAcc = utfAcc << 6 | UInt32(b & 0x3F); utfNeed -= 1
                    if utfNeed == 0 { scalar(Unicode.Scalar(utfAcc) ?? "\u{FFFD}") }
                    continue
                }
                utfNeed = 0; scalar("\u{FFFD}")
            }
            if b < 0x80 { scalar(Unicode.Scalar(b)) }
            else if b & 0xE0 == 0xC0 { utfAcc = UInt32(b & 0x1F); utfNeed = 1 }
            else if b & 0xF0 == 0xE0 { utfAcc = UInt32(b & 0x0F); utfNeed = 2 }
            else if b & 0xF8 == 0xF0 { utfAcc = UInt32(b & 0x07); utfNeed = 3 }
            else { scalar("\u{FFFD}") }
        }
    }

    private func scalar(_ u: Unicode.Scalar) {
        let v = u.value
        switch state {
        case .ground:
            if v < 0x20 || v == 0x7F { control(v) } else { put(u) }
        case .esc:
            state = .ground
            switch u {
            case "[": state = .csi; params = []; colon = []; cur = -1; sepColon = false; prefix = 0; inter = 0
            case "]": state = .osc; oscBuf = ""
            case "P", "X", "^", "_": state = .str
            case "(", ")", "*", "+", "#", "%", " ": state = .skip1
            case "7": saved = (x, y, pen)
            case "8": x = min(saved.x, cols - 1); y = min(saved.y, rows - 1); pen = saved.pen; wrapPending = false
            case "D": index()
            case "E": x = 0; index()
            case "M": reverseIndex()
            case "c": reset()
            default: if v < 0x20 { control(v) }
            }
        case .skip1: state = .ground
        case .csi:
            switch v {
            case 0x30...0x39: cur = (cur < 0 ? 0 : min(cur, 99_999)) * 10 + Int(v - 0x30)
            case 0x3A, 0x3B: params.append(cur); colon.append(sepColon); cur = -1; sepColon = v == 0x3A
            case 0x3C...0x3F: prefix = UInt8(v)
            case 0x20...0x2F: inter = UInt8(v)
            case 0x40...0x7E:
                params.append(cur); colon.append(sepColon)
                state = .ground
                csi(UInt8(v))
            case 0x1B: state = .esc
            default: if v < 0x20 { control(v) }
            }
        case .osc, .oscEsc:
            if v == 0x07 || (state == .oscEsc && u == "\\") { state = .ground; osc() }
            else if v == 0x1B { state = .oscEsc }
            else { state = .osc; if oscBuf.unicodeScalars.count < 2048 { oscBuf.unicodeScalars.append(u) } }
        case .str, .strEsc:
            if v == 0x07 || (state == .strEsc && u == "\\") { state = .ground }
            else { state = v == 0x1B ? .strEsc : .str }
        }
    }

    private func control(_ v: UInt32) {
        switch v {
        case 0x08: if x > 0 { x -= 1 }; wrapPending = false
        case 0x09: x = min(cols - 1, (x / 8 + 1) * 8); wrapPending = false
        case 0x0A, 0x0B, 0x0C: index()
        case 0x0D: x = 0; wrapPending = false
        case 0x1B: state = .esc
        default: break
        }
    }

    /// Columns a scalar takes: 0 joins the previous character, 2 is double width (CJK, emoji).
    static func width(_ u: Unicode.Scalar) -> Int {
        let v = u.value
        if v < 0x300 { return 1 }
        switch u.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        if (0x1F3FB...0x1F3FF).contains(v) { return 0 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF, 0x20000...0x3FFFD: return 2
        default: return u.properties.isEmojiPresentation ? 2 : 1
        }
    }

    private func put(_ u: Unicode.Scalar) {
        let w = Self.width(u)
        var px = wrapPending ? x : x - 1                       // the cell holding the previous character
        if px >= 0, lines[y][px].flags & TermCell.wideTail != 0 { px -= 1 }
        if px >= 0, w == 0 || lines[y][px].ch.unicodeScalars.last == "\u{200D}" {
            var s = String(lines[y][px].ch); s.unicodeScalars.append(u)
            if s.count == 1 { lines[y][px].ch = Character(s); return }
        }
        if w == 0 { return }
        if autowrap, wrapPending || (w == 2 && x == cols - 1) { x = 0; index() }
        wrapPending = false
        if w == 2, x == cols - 1 { x = cols - 2 }
        if insertMode { lines[y].insert(contentsOf: Array(repeating: blank, count: w), at: x); lines[y].removeLast(w) }
        if lines[y][x].flags & TermCell.wideTail != 0, x > 0 { lines[y][x - 1] = blank }
        var c = pen; c.ch = Character(u)
        lines[y][x] = c
        if w == 2 { c.ch = " "; c.flags |= TermCell.wideTail; lines[y][x + 1] = c }
        lastChar = u
        x += w
        if x >= cols { x = cols - 1; wrapPending = true }
    }

    // MARK: Movement and scrolling

    private var blank: TermCell { var c = TermCell(); c.bg = pen.bg; return c }
    private var blankLine: [TermCell] { Array(repeating: blank, count: cols) }

    private func pushScrollback(_ l: [TermCell]) {
        scrollback.append(l)
        if scrollback.count > maxScrollback { dropped += scrollback.count - maxScrollback; scrollback.removeFirst(scrollback.count - maxScrollback) }
    }
    private func index() {
        wrapPending = false
        if y == bottom { scrollUp(1) } else if y < rows - 1 { y += 1 }
    }
    private func reverseIndex() {
        wrapPending = false
        if y == top { scrollDown(1) } else if y > 0 { y -= 1 }
    }
    private func scrollUp(_ n: Int, from: Int? = nil) {
        let t = from ?? top
        for _ in 0..<min(n, bottom - t + 1) {
            let l = lines.remove(at: t)
            if t == 0, !altScreen { pushScrollback(l) }
            lines.insert(blankLine, at: bottom)
        }
    }
    private func scrollDown(_ n: Int, from: Int? = nil) {
        let t = from ?? top
        for _ in 0..<min(n, bottom - t + 1) { lines.remove(at: bottom); lines.insert(blankLine, at: t) }
    }
    private func move(x nx: Int, y ny: Int) { x = min(max(0, nx), cols - 1); y = min(max(0, ny), rows - 1); wrapPending = false }
    private func erase(_ row: Int, _ from: Int, _ to: Int) {
        guard from < to else { return }
        for i in max(0, from)..<min(cols, to) { lines[row][i] = blank }
    }
    private func setAlt(_ on: Bool) {
        guard on != altScreen else { return }
        if on { mainLines = lines; mainCursor = (x, y); lines = Array(repeating: Array(repeating: TermCell(), count: cols), count: rows) }
        else if let m = mainLines { lines = m; mainLines = nil; move(x: mainCursor.0, y: mainCursor.1) }
        altScreen = on; top = 0; bottom = rows - 1
    }
    private func reset() {
        setAlt(false)
        lines = Array(repeating: Array(repeating: TermCell(), count: cols), count: rows)
        pen = TermCell(); x = 0; y = 0; top = 0; bottom = rows - 1
        wrapPending = false; autowrap = true; insertMode = false; cursorVisible = true; appCursorKeys = false; bracketedPaste = false
    }

    // MARK: Sequences

    private func osc() {
        guard let i = oscBuf.firstIndex(of: ";") else { return }
        if ["0", "2"].contains(oscBuf[..<i]) { title = String(oscBuf[oscBuf.index(after: i)...]) }
    }

    private func csi(_ final: UInt8) {
        func p(_ i: Int, _ d: Int = 1) -> Int { i < params.count && params[i] > 0 ? params[i] : d }
        let n = p(0), ch = Character(Unicode.Scalar(final))
        if prefix == UInt8(ascii: "?") {
            guard ch == "h" || ch == "l" else { return }
            let on = ch == "h"
            for m in params {
                switch m {
                case 1: appCursorKeys = on
                case 7: autowrap = on
                case 25: cursorVisible = on
                case 47, 1047: setAlt(on)
                case 1049:
                    if on { saved = (x, y, pen); setAlt(true) } else { setAlt(false); move(x: saved.x, y: saved.y); pen = saved.pen }
                case 2004: bracketedPaste = on
                default: break
                }
            }
            return
        }
        if prefix != 0 {
            if ch == "c", prefix == UInt8(ascii: ">") { replies.append("\u{1B}[>0;10;1c") }
            return
        }
        if inter != 0 { return }
        switch ch {
        case "A": move(x: x, y: max(y - n, y >= top ? top : 0))
        case "B", "e": move(x: x, y: min(y + n, y <= bottom ? bottom : rows - 1))
        case "C", "a": move(x: x + n, y: y)
        case "D": move(x: x - n, y: y)
        case "E": move(x: 0, y: y + n)
        case "F": move(x: 0, y: y - n)
        case "G", "`": move(x: n - 1, y: y)
        case "H", "f": move(x: p(1) - 1, y: n - 1)
        case "d": move(x: x, y: n - 1)
        case "J":
            switch p(0, 0) {
            case 0: erase(y, x, cols); for r in (y + 1)..<max(y + 1, rows) { erase(r, 0, cols) }
            case 1: for r in 0..<y { erase(r, 0, cols) }; erase(y, 0, x + 1)
            case 2: for r in 0..<rows { erase(r, 0, cols) }
            case 3: dropped += scrollback.count; scrollback = []
            default: break
            }
            wrapPending = false
        case "K":
            switch p(0, 0) {
            case 0: erase(y, x, cols)
            case 1: erase(y, 0, x + 1)
            default: erase(y, 0, cols)
            }
            wrapPending = false
        case "L": if y >= top, y <= bottom { scrollDown(n, from: y); x = 0 }
        case "M":
            if y >= top, y <= bottom {
                for _ in 0..<min(n, bottom - y + 1) { lines.remove(at: y); lines.insert(blankLine, at: bottom) }
                x = 0
            }
        case "P":
            let k = min(n, cols - x)
            lines[y].removeSubrange(x..<(x + k)); lines[y].append(contentsOf: Array(repeating: blank, count: k))
        case "@":
            let k = min(n, cols - x)
            lines[y].insert(contentsOf: Array(repeating: blank, count: k), at: x); lines[y].removeLast(k)
        case "X": erase(y, x, x + n)
        case "S": scrollUp(n)
        case "T": scrollDown(n)
        case "b": if let c = lastChar { for _ in 0..<min(n, cols * rows) { put(c) } }
        case "m": sgr()
        case "r":
            let t = n - 1, b = p(1, rows) - 1
            if t < b, b < rows { top = t; bottom = b } else { top = 0; bottom = rows - 1 }
            move(x: 0, y: 0)
        case "s": saved = (x, y, pen)
        case "u": move(x: saved.x, y: saved.y); pen = saved.pen
        case "h", "l": if params.contains(4) { insertMode = ch == "h" }
        case "n":
            if n == 5 { replies.append("\u{1B}[0n") } else if n == 6 { replies.append("\u{1B}[\(y + 1);\(x + 1)R") }
        case "c": replies.append("\u{1B}[?62;22c")
        default: break
        }
    }

    private func sgr() {
        var i = 0
        func v(_ k: Int) -> Int { k < params.count ? max(0, params[k]) : 0 }
        /// Extended colour after 38/48: `5;n`, `2;r;g;b` or the colon form `2::r:g:b`.
        func colour() -> UInt32 {
            switch v(i + 1) {
            case 5: defer { i += 2 }; return 1 << 24 | UInt32(v(i + 2) & 0xFF)
            case 2:
                let cs = (i + 5 < params.count && colon[i + 5] && colon[i + 2]) ? 1 : 0     // colour-space slot present
                defer { i += 4 + cs }
                return 2 << 24 | UInt32(v(i + 2 + cs) & 0xFF) << 16 | UInt32(v(i + 3 + cs) & 0xFF) << 8 | UInt32(v(i + 4 + cs) & 0xFF)
            default: i = params.count; return 0
            }
        }
        while i < params.count {
            let c = v(i)
            switch c {
            case 0: pen = TermCell()
            case 1: pen.flags |= TermCell.bold
            case 2: pen.flags |= TermCell.dim
            case 3: pen.flags |= TermCell.italic
            case 4: pen.flags |= TermCell.underline
            case 7: pen.flags |= TermCell.inverse
            case 9: pen.flags |= TermCell.strike
            case 22: pen.flags &= ~(TermCell.bold | TermCell.dim)
            case 23: pen.flags &= ~TermCell.italic
            case 24: pen.flags &= ~TermCell.underline
            case 27: pen.flags &= ~TermCell.inverse
            case 29: pen.flags &= ~TermCell.strike
            case 30...37: pen.fg = 1 << 24 | UInt32(c - 30)
            case 38: pen.fg = colour()
            case 39: pen.fg = 0
            case 40...47: pen.bg = 1 << 24 | UInt32(c - 40)
            case 48: pen.bg = colour()
            case 49: pen.bg = 0
            case 90...97: pen.fg = 1 << 24 | UInt32(c - 90 + 8)
            case 100...107: pen.bg = 1 << 24 | UInt32(c - 100 + 8)
            default: break
            }
            i += 1
        }
    }
}

/// A child process on its own pseudo-terminal. Output arrives on `queue` (main unless given); `close()` hangs up and reaps the child.
/// Pass the handlers to `init`, or set them on `queue` before it runs again, so no output arrives before they are in place.
@_spi(Internal) public final class Pty: Sendable {
    @_spi(Internal) public let pid: pid_t
    @_spi(Internal) public var onData: (@Sendable ([UInt8]) -> Void)? {
        get { state.withLock { $0.onData } }
        set { state.withLock { $0.onData = newValue } }
    }
    @_spi(Internal) public var onExit: (@Sendable (Int32) -> Void)? {
        get { state.withLock { $0.onExit } }
        set { state.withLock { $0.onExit = newValue } }
    }
    private struct State {
        var pending: [UInt8] = [], scheduled = false, closed = false
        var onData: (@Sendable ([UInt8]) -> Void)?, onExit: (@Sendable (Int32) -> Void)?
    }
    private let fd: Int32
    private let state: OSAllocatedUnfairLock<State>
    private let writer = DispatchQueue(label: "studio.pty.write")
    private let queue: DispatchQueue

    /// Nil when `args[0]` is not executable or the folder `cwd` does not exist. Returns once the child owns its terminal, so a ctrl-c
    /// written next interrupts it.
    @_spi(Internal) public init?(_ args: [String], cwd: String, env: [String: String], cols: Int, rows: Int, queue: DispatchQueue = .main,
                 onData: (@Sendable ([UInt8]) -> Void)? = nil, onExit: (@Sendable (Int32) -> Void)? = nil) {
        self.queue = queue
        state = OSAllocatedUnfairLock(initialState: State(onData: onData, onExit: onExit))
        guard let exe = args.first, FileManager.default.isExecutableFile(atPath: exe), Files.isDir(cwd) else { return nil }
        var size = winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(2, cols)), ws_xpixel: 0, ws_ypixel: 0)
        // Everything the child needs is allocated before the fork: after it, only async-signal-safe calls are allowed.
        let argv = args.map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let dir = strdup(cwd), maxFd = getdtablesize()
        defer { argv.forEach { free($0) }; envp.forEach { free($0) }; free(dir) }
        var master: Int32 = -1, unblocked = sigset_t()
        sigemptyset(&unblocked)
        // `forkpty` returns here before the child has claimed the terminal, and a ctrl-c written until then reaches nobody. So the child
        // writes a byte to this pipe once the terminal is its own and its signals are set.
        var ends: [Int32] = [-1, -1], byte: UInt8 = 1
        guard pipe(&ends) == 0 else { return nil }
        let (readEnd, writeEnd) = (ends[0], ends[1])
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC); _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        let child = forkpty(&master, nil, nil, &size)
        if child < 0 { Darwin.close(readEnd); Darwin.close(writeEnd); return nil }
        if child == 0 {
            // Ctrl-c must reach the command, and a closed pipe must end it. The host can ignore those signals, which outlives exec (`Sh`
            // ignores SIGPIPE, a script's background job starts with SIGINT ignored), and a pool or dispatch thread blocks them.
            var number: Int32 = 1
            while number < NSIG { signal(number, SIG_DFL); number += 1 }
            sigprocmask(SIG_SETMASK, &unblocked, nil)
            _ = Darwin.write(writeEnd, &byte, 1)
            var f: Int32 = 3
            while f < maxFd { Darwin.close(f); f += 1 }       // the app's files and sockets stay out of the shell
            if chdir(dir) != 0 { _exit(127) }               // never run the command in the host's own folder
            execve(argv[0], argv, envp)
            _exit(127)
        }
        Darwin.close(writeEnd)
        var ready = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
        while poll(&ready, 1, 1000) < 0, errno == EINTR {}       // a child that dies first ends the wait too
        Darwin.close(readEnd)
        pid = child; fd = master
        Thread.detachNewThread { [self, master] in readLoop(master, child) }
    }

    deinit { close() }

    private func readLoop(_ fd: Int32, _ child: pid_t) {
        var buf = [UInt8](repeating: 0, count: 65536), status: Int32 = 0, reaped = false
        while true {
            if isClosed { break }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, 250)
            if r == 0 { continue }
            if r < 0 { if errno == EINTR { continue }; break }
            let n = read(fd, &buf, buf.count)
            if n <= 0 { if n < 0, errno == EINTR || errno == EAGAIN { continue }; break }
            while backlog > 1 << 20, !isClosed { usleep(2000) }     // let the screen catch up with a flood of output
            let chunk = Array(buf[0..<n])
            let go = state.withLock { s in
                s.pending.append(contentsOf: chunk)
                defer { s.scheduled = true }
                return !s.scheduled
            }
            if go { queue.async { [weak self] in self?.drain() } }
        }
        var pause: UInt32 = 1000                                    // a command can close its terminal and run on: the owner may still close it
        while !isClosed, !reaped {
            reaped = waitpid(child, &status, WNOHANG) != 0
            if !reaped { usleep(pause); pause = min(pause * 2, 50_000) }
        }
        if !reaped {                                                // owner closed it: hang up, then insist
            kill(-child, SIGHUP); kill(child, SIGHUP)
            for _ in 0..<20 where !reaped { reaped = waitpid(child, &status, WNOHANG) != 0; if !reaped { usleep(50_000) } }
            if !reaped { kill(-child, SIGKILL); kill(child, SIGKILL); waitpid(child, &status, 0) }
        }
        state.withLock { $0.closed = true; Darwin.close(fd) }
        let code = status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
        queue.async { [weak self] in self?.drain(); self?.onExit?(code) }
    }

    private var isClosed: Bool { state.withLock { $0.closed } }
    private var backlog: Int { state.withLock { $0.pending.count } }
    private func drain() {
        let (d, onData) = state.withLock { s in
            defer { s.pending = []; s.scheduled = false }
            return (s.pending, s.onData)
        }
        if !d.isEmpty { onData?(d) }
    }

    // A queued write or resize can race the reader reaping the child. Pin this file description for the syscall.
    private func duplicateOpenFD() -> Int32 { state.withLock { $0.closed ? -1 : dup(fd) } }

    @_spi(Internal) public func write(_ text: String) { write(Array(text.utf8)) }
    @_spi(Internal) public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, !isClosed else { return }
        writer.async { [weak self] in
            guard let self else { return }
            let fd = duplicateOpenFD()
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var off = 0
            while off < bytes.count, !isClosed {
                let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if n > 0 { off += n } else if errno == EINTR || errno == EAGAIN { usleep(1000) } else { return }
            }
        }
    }

    @_spi(Internal) public func resize(cols: Int, rows: Int) {
        let fd = duplicateOpenFD()
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var size = winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(2, cols)), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(fd, TIOCSWINSZ, &size)
    }

    /// Hang up: the child gets SIGHUP (SIGKILL after a second) and `onExit` no longer matters to the caller.
    @_spi(Internal) public func close() { state.withLock { $0.closed = true } }
}
#endif
