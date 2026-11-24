// Text embeddings on device: a Core ML sentence model (a directory with info.json, vocab.txt and model.mlmodelc) and its WordPiece
// tokenizer. Kept apart from SwilChainRAG so retrieval never links CoreML; any Embedder can stand in.
import Accelerate
import CoreML
import Foundation
@_spi(Internal) import SwilChainCore

/// Finds and caches the installed model: the first of `dirs` holding an `info.json`, loaded once per directory.
public actor EmbedderLoader {
    private let dirs: @Sendable () -> [String], enabled: @Sendable () -> Bool
    private var cache: [String: any Embedder] = [:]
    private let executor = DispatchSerialQueue(label: "swilchain.embed.loader")
    /// Dedicated executor for blocking model loading.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// `dirs` and `enabled` are read on every call, so an installed model or a changed setting takes effect at once.
    public init(dirs: @escaping @Sendable () -> [String], enabled: @escaping @Sendable () -> Bool = { true }) {
        self.dirs = dirs
        self.enabled = enabled
    }

    /// The first directory that holds a model, whether or not it loads.
    public nonisolated var installedDir: String? { dirs().first { Files.exists(Files.join($0, "info.json")) } }

    /// The model in use, or nil when none is installed, it fails to load or `enabled` is false.
    public var current: (any Embedder)? {
        guard enabled(), let dir = installedDir else { return nil }
        if let e = cache[dir] { return e }
        guard let e = CoreMLEmbedder(dir: dir) else { return nil }
        cache[dir] = e
        return e
    }
}

/// BERT tokenizer: clean, optionally lowercase and strip accents, split on whitespace and punctuation, then greedy longest-match pieces.
@_spi(Internal) public struct WordPiece: Sendable {
    @_spi(Internal) public let vocab: [String: Int32]
    @_spi(Internal) public let lowercase: Bool
    @_spi(Internal) public let unk: Int32, cls: Int32, sep: Int32

    @_spi(Internal) public init?(vocabFile: String, lowercase: Bool) {
        guard let text = Files.read(vocabFile) else { return nil }
        var v: [String: Int32] = [:]
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where !line.isEmpty { v[String(line)] = Int32(i) }
        guard let unk = v["[UNK]"], let cls = v["[CLS]"], let sep = v["[SEP]"] else { return nil }
        (vocab, self.lowercase, self.unk, self.cls, self.sep) = (v, lowercase, unk, cls, sep)
    }

    @_spi(Internal) public static func isPunctuation(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 33...47, 58...64, 91...96, 123...126: return true
        default: break
        }
        switch u.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }

    @_spi(Internal) public static func isCJK(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF, 0xF900...0xFAFF, 0x2F800...0x2FA1F: return true
        default: return false
        }
    }

    /// Token ids with [CLS] first and [SEP] last, at most `max` long.
    @_spi(Internal) public func encode(_ text: String, max: Int) -> [Int32] {
        var ids: [Int32] = [cls], word: [Unicode.Scalar] = []
        func flush() {
            guard !word.isEmpty else { return }
            defer { word.removeAll(keepingCapacity: true) }
            if word.count > 100 { ids.append(unk); return }
            var pieces: [Int32] = [], start = 0
            while start < word.count {
                var end = word.count, found: Int32?
                while end > start {
                    var s = String.UnicodeScalarView()
                    s.append(contentsOf: word[start..<end])
                    if let id = vocab[(start > 0 ? "##" : "") + String(s)] { found = id; break }
                    end -= 1
                }
                guard let id = found else { ids.append(unk); return }
                pieces.append(id)
                start = end
            }
            ids += pieces
        }
        let source = lowercase ? text.lowercased().decomposedStringWithCanonicalMapping : text
        for u in source.unicodeScalars {
            if ids.count >= max { break }
            let cat = u.properties.generalCategory
            if u == " " || u == "\t" || u == "\n" || u == "\r" || cat == .spaceSeparator { flush(); continue }
            if u.value == 0 || u.value == 0xFFFD || cat == .control || cat == .format || cat == .unassigned || cat == .privateUse || cat == .surrogate { continue }
            if lowercase, cat == .nonspacingMark { continue }
            if WordPiece.isPunctuation(u) || WordPiece.isCJK(u) {
                flush()
                word = [u]
                flush()
            } else { word.append(u) }
        }
        flush()
        return Array(ids.prefix(max - 1)) + [sep]
    }
}

/// Sentence model compiled for Core ML: inputs `input_ids` and `attention_mask` (1 × tokens), output `embedding` (unit length).
public actor CoreMLEmbedder: Embedder {
    public let id: String
    private let executor = DispatchSerialQueue(label: "swilchain.embed.prediction")
    /// Dedicated executor for Core ML predictions.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    private let model: MLModel, tokenizer: WordPiece, maxTokens: Int, queryPrefix: String

    /// Loads a prepared model and tokenizer directory, returning nil if either is unavailable.
    public init?(dir: String) {
        guard let info = Files.read(Files.join(dir, "info.json")).flatMap(JSON.parse), !info["id"].s.isEmpty,
              let tok = WordPiece(vocabFile: Files.join(dir, "vocab.txt"), lowercase: info["lowercase"] != .bool(false)) else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly          // token counts vary per text; the CPU path needs no per-shape compilation and is fast enough for a small model
        guard let m = try? MLModel(contentsOf: URL(fileURLWithPath: Files.join(dir, "model.mlmodelc")), configuration: cfg) else { return nil }
        (id, model, tokenizer, maxTokens, queryPrefix) = (info["id"].s, m, tok, max(8, info["max_tokens"].int), info["query_prefix"].s)
    }

    public func embed(_ text: String, query: Bool) -> [Float]? {
        let ids = tokenizer.encode((query ? queryPrefix : "") + text, max: maxTokens), shape = [1, NSNumber(value: ids.count)]
        guard ids.count > 2, let a = try? MLMultiArray(shape: shape, dataType: .int32), let mask = try? MLMultiArray(shape: shape, dataType: .int32) else { return nil }
        for (i, t) in ids.enumerated() {
            a[i] = NSNumber(value: t)
            mask[i] = 1
        }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["input_ids": a, "attention_mask": mask]),
              let e = try? model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue, e.count > 0 else { return nil }
        var v = (0..<e.count).map { e[$0].floatValue }
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        guard norm > 0, norm.isFinite else { return nil }
        var scale = 1 / norm.squareRoot()
        vDSP_vsmul(v, 1, &scale, &v, 1, vDSP_Length(v.count))
        return v
    }
}
