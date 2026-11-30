// The on-device embedder without a model: WordPiece over a tiny vocabulary (cleaning, case and accents, punctuation, CJK,
// pieces and unknown words, sequence limits) and EmbedderLoader with missing or incomplete model files. Loading a compiled
// model and its predictions need a real Core ML model and are not covered here.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainEmbed
import XCTest

final class WordPieceTests: Base {
    /// Line numbers are ids, so the blank line 13 leaves a gap: "Hello" is 14.
    static let vocab = ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "hello", "world", ",", "!", "un", "##aff", "##able", "cafe", "中", "", "Hello", "##o"]

    func tokenizer(lowercase: Bool) throws -> (WordPiece, (String, Int) -> [String]) {
        let file = Files.join(tmp, "vocab.txt")
        try Files.write(file, Self.vocab.joined(separator: "\n") + "\n")
        let wp = try XCTUnwrap(WordPiece(vocabFile: file, lowercase: lowercase))
        let names = Dictionary(uniqueKeysWithValues: wp.vocab.map { ($1, $0) })
        return (wp, { text, max in wp.encode(text, max: max).map { names[$0] ?? "?" } })
    }

    func testNormalizationPunctuationAndUnknownWords() throws {
        let (wp, t) = try tokenizer(lowercase: true)
        XCTAssertEqual([wp.unk, wp.cls, wp.sep, wp.vocab["Hello"]], [1, 2, 3, 14])
        XCTAssertEqual(t("Héllo, WORLD!", 64), ["[CLS]", "hello", ",", "world", "!", "[SEP]"])          // lowercased, accent stripped
        XCTAssertEqual(t("Café", 64), ["[CLS]", "cafe", "[SEP]"])
        XCTAssertEqual(t("hello,world!", 64), ["[CLS]", "hello", ",", "world", "!", "[SEP]"])           // punctuation splits words
        XCTAssertEqual(t("hel\u{0}lo hel\u{FFFD}lo hel\u{200B}lo hel\u{7}lo", 64), ["[CLS]"] + Array(repeating: "hello", count: 4) + ["[SEP]"])
        XCTAssertEqual(t("hello\tworld\nhello\r\u{00A0}world", 64), ["[CLS]", "hello", "world", "hello", "world", "[SEP]"])
        XCTAssertEqual(t("中中hello", 64), ["[CLS]", "中", "中", "hello", "[SEP]"])                        // each CJK character alone
        XCTAssertEqual(t("unaffable", 64), ["[CLS]", "un", "##aff", "##able", "[SEP]"])                  // greedy longest match
        XCTAssertEqual(t("unaffablex affable zebra", 64), ["[CLS]", "[UNK]", "[UNK]", "[UNK]", "[SEP]"])  // one piece missing: the whole word
        let long = "hello" + String(repeating: "o", count: 95)
        XCTAssertEqual(t(long, 200).count, 2 + 1 + 95)                                                    // 100 characters: pieces
        XCTAssertEqual(t(long + "o", 200), ["[CLS]", "[UNK]", "[SEP]"])                                   // 101: unknown
        let (_, cased) = try tokenizer(lowercase: false)
        XCTAssertEqual(cased("Hello hello Héllo", 64), ["[CLS]", "Hello", "hello", "[UNK]", "[SEP]"])     // case and accents kept
    }

    func testSequenceBoundaries() throws {
        let (wp, t) = try tokenizer(lowercase: true)
        XCTAssertEqual(t("hello world", 4), ["[CLS]", "hello", "world", "[SEP]"])                         // exactly fits
        XCTAssertEqual(t("hello world hello", 4), ["[CLS]", "hello", "world", "[SEP]"])                   // cut, [SEP] kept
        XCTAssertEqual(t("unaffable", 4), ["[CLS]", "un", "##aff", "[SEP]"])                              // a word's pieces can be cut
        XCTAssertEqual(t("hello", 2), ["[CLS]", "[SEP]"])
        XCTAssertEqual(t("", 8), ["[CLS]", "[SEP]"])                                                       // nothing to embed: CoreMLEmbedder returns nil
        for max in 2...12 { XCTAssertLessThanOrEqual(wp.encode(String(repeating: "hello unaffable, ", count: 9), max: max).count, max) }
    }

    func testMissingVocabularyOrModelFilesMeanNoModel() async throws {
        XCTAssertNil(WordPiece(vocabFile: Files.join(tmp, "none.txt"), lowercase: true))
        try Files.write(Files.join(tmp, "nounk.txt"), "[PAD]\n[CLS]\n[SEP]\nhello\n")
        XCTAssertNil(WordPiece(vocabFile: Files.join(tmp, "nounk.txt"), lowercase: true))
        let a = Files.join(tmp, "a"), b = Files.join(tmp, "b"), enabled = Locked(true)
        try Files.mkdir(a)
        try Files.mkdir(b)
        let loader = EmbedderLoader(dirs: { [a, b] }, enabled: { enabled.v })
        XCTAssertNil(loader.installedDir)
        try Files.write(Files.join(b, "info.json"), #"{"id":"m-1","max_tokens":512}"#)
        try Files.write(Files.join(b, "vocab.txt"), Self.vocab.joined(separator: "\n"))
        XCTAssertEqual(loader.installedDir, b)
        let noCompiledModel = await loader.current
        XCTAssertNil(noCompiledModel)
        XCTAssertNil(CoreMLEmbedder(dir: b))
        try Files.write(Files.join(a, "info.json"), #"{"max_tokens":512}"#)                              // no id
        XCTAssertEqual(loader.installedDir, a)                                                             // the first with info.json, loadable or not
        XCTAssertNil(CoreMLEmbedder(dir: a))
        try Files.write(Files.join(a, "info.json"), "not json")
        XCTAssertNil(CoreMLEmbedder(dir: a))
        enabled.v = false
        let off = await loader.current
        XCTAssertNil(off)
    }
}
