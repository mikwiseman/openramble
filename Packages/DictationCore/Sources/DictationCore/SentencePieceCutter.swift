import Foundation

/// Pure-Swift SentencePiece tokenizer (Unigram Viterbi and BPE) matching
/// Google's `sentencepiece` (`SentencePieceProcessor.encode(w, out_type=str)`).
///
/// Used by `OreLipsReader` to split words into FLARE's decoder pieces using the
/// `spm.model` and `dict.wrd.txt` tables embedded inside the single `flare-lips`
/// GGUF file (no separate model files, no Python or C++ runtime dependency).
public struct SentencePieceCutter: Sendable, Equatable {
    public enum ModelType: Int, Sendable, Equatable {
        case unigram = 1
        case bpe = 2
        case word = 3
        case char = 4
    }

    public enum PieceType: UInt32, Sendable, Equatable {
        case normal = 1
        case unknown = 2
        case control = 3
        case userDefined = 4
        case unused = 5
        case byte = 6
    }

    public struct Entry: Sendable, Equatable {
        public let piece: String
        public let score: Float
        public let type: PieceType

        public init(piece: String, score: Float, type: PieceType = .normal) {
            self.piece = piece
            self.score = score
            self.type = type
        }
    }

    public struct Spec: Sendable, Equatable {
        public let modelType: ModelType
        public let unkID: Int
        public let byteFallback: Bool
        public let addDummyPrefix: Bool
        public let removeExtraWhitespaces: Bool
        public let escapeWhitespaces: Bool
        public let treatWhitespaceAsSuffix: Bool
        public let normalizerName: String

        public init(
            modelType: ModelType = .unigram,
            unkID: Int = 0,
            byteFallback: Bool = false,
            addDummyPrefix: Bool = true,
            removeExtraWhitespaces: Bool = true,
            escapeWhitespaces: Bool = true,
            treatWhitespaceAsSuffix: Bool = false,
            normalizerName: String = "nmt_nfkc"
        ) {
            self.modelType = modelType
            self.unkID = unkID
            self.byteFallback = byteFallback
            self.addDummyPrefix = addDummyPrefix
            self.removeExtraWhitespaces = removeExtraWhitespaces
            self.escapeWhitespaces = escapeWhitespaces
            self.treatWhitespaceAsSuffix = treatWhitespaceAsSuffix
            self.normalizerName = normalizerName
        }
    }

    public let entries: [Entry]
    public let spec: Spec

    private struct TrieNode: Sendable, Equatable {
        var children: [UInt8: Int] = [:]
        var entryIndex: Int = -1
    }

    private let trie: [TrieNode]
    private let minNormalScore: Float
    private let bytePieces: Set<String>
    private let normalScores: [String: Float]
    private let userDefinedPieces: Set<String>

    /// Penalty subtracted from the minimum normal-piece score for unknown
    /// characters (`kUnkPenalty` in `sentencepiece/src/unigram_model.cc`).
    private static let unkPenalty: Float = 10.0

    public init(entries: [Entry], spec: Spec = Spec()) {
        self.entries = entries
        self.spec = spec

        var nodes = [TrieNode()]
        var minScore = Float.greatestFiniteMagnitude
        var bytes: Set<String> = []
        var scores: [String: Float] = [:]
        var userDef: Set<String> = []

        for (idx, entry) in entries.enumerated() {
            switch entry.type {
            case .normal:
                if entry.score < minScore {
                    minScore = entry.score
                }
                if scores[entry.piece] == nil {
                    scores[entry.piece] = entry.score
                }
                Self.insertTrie(&nodes, utf8: Array(entry.piece.utf8), entryIndex: idx, preferOverwrite: false)
            case .userDefined:
                userDef.insert(entry.piece)
                Self.insertTrie(&nodes, utf8: Array(entry.piece.utf8), entryIndex: idx, preferOverwrite: true)
            case .byte:
                bytes.insert(entry.piece)
            case .unknown, .control, .unused:
                break
            }
        }

        self.trie = nodes
        self.minNormalScore = minScore == Float.greatestFiniteMagnitude ? 0.0 : minScore
        self.bytePieces = bytes
        self.normalScores = scores
        self.userDefinedPieces = userDef
    }

    private static func insertTrie(
        _ nodes: inout [TrieNode],
        utf8: [UInt8],
        entryIndex: Int,
        preferOverwrite: Bool
    ) {
        guard !utf8.isEmpty else { return }
        var cur = 0
        for byte in utf8 {
            if let next = nodes[cur].children[byte] {
                cur = next
            } else {
                let next = nodes.count
                nodes.append(TrieNode())
                nodes[cur].children[byte] = next
                cur = next
            }
        }
        if nodes[cur].entryIndex < 0 || preferOverwrite {
            nodes[cur].entryIndex = entryIndex
        }
    }

    /// Builds a `{symbol: id}` lookup table from a Fairseq `dict.wrd.txt`
    /// symbol list (matching `{w: i for i, w in enumerate(load_symbols(...))}`).
    public static func buildDictTable(_ symbols: [String]) -> [String: Int] {
        var map: [String: Int] = [:]
        map.reserveCapacity(symbols.count)
        for (i, sym) in symbols.enumerated() {
            map[sym] = i
        }
        return map
    }

    /// Encodes `text` into SentencePiece piece strings
    /// (`SentencePieceProcessor.encode(text, out_type=str)`).
    public func encodePieces(_ text: String) -> [String] {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return [] }
        switch spec.modelType {
        case .unigram:
            return encodeUnigram(normalized)
        case .bpe:
            return encodeBPE(normalized)
        case .char:
            return encodeChar(normalized)
        case .word:
            return encodeWord(normalized)
        }
    }

    /// Encodes `text` into Fairseq decoder token IDs via `dict`, mapping any
    /// piece absent from `dict` to `unkID` (default `3`, `<unk>`).
    public func encodeDictIDs(_ text: String, dict: [String: Int], unkID: Int = 3) -> [Int] {
        encodePieces(text).map { dict[$0] ?? unkID }
    }

    // MARK: - Normalization

    /// Normalizes input text following SentencePiece's `NormalizerSpec`.
    public func normalize(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let normName = spec.normalizerName.lowercased()
        let isNMT = normName.contains("nmt")
        let useNFKC = normName.contains("nfkc")
        let caseFold = normName.hasSuffix("_cf")

        var s = text
        if isNMT {
            var cleaned = String.UnicodeScalarView()
            cleaned.reserveCapacity(s.unicodeScalars.count)
            for scalar in s.unicodeScalars {
                if Self.isNMTDroppedControl(scalar) { continue }
                if Self.isNMTWhitespace(scalar) {
                    cleaned.append(" ")
                } else {
                    cleaned.append(scalar)
                }
            }
            s = String(cleaned)
        }

        if useNFKC {
            s = s.precomposedStringWithCompatibilityMapping
            if isNMT {
                var remapped = String.UnicodeScalarView()
                remapped.reserveCapacity(s.unicodeScalars.count)
                for scalar in s.unicodeScalars {
                    if Self.isNMTDroppedControl(scalar) { continue }
                    if Self.isNMTWhitespace(scalar) {
                        remapped.append(" ")
                    } else {
                        remapped.append(scalar)
                    }
                }
                s = String(remapped)
            }
        }

        if caseFold {
            s = s.lowercased()
        }

        if spec.removeExtraWhitespaces {
            var collapsed = String.UnicodeScalarView()
            collapsed.reserveCapacity(s.unicodeScalars.count)
            var inSpace = true  // strips leading spaces
            for scalar in s.unicodeScalars {
                if scalar == " " || (!isNMT && Self.isASCIIWhitespace(scalar)) {
                    if !inSpace {
                        collapsed.append(" ")
                        inSpace = true
                    }
                } else {
                    collapsed.append(scalar)
                    inSpace = false
                }
            }
            if collapsed.last == " " {
                collapsed.removeLast()
            }
            s = String(collapsed)
        }

        guard !s.isEmpty else { return "" }

        if spec.addDummyPrefix {
            if spec.treatWhitespaceAsSuffix {
                s.append(" ")
            } else {
                s = " " + s
            }
        }

        if spec.escapeWhitespaces {
            s = s.replacingOccurrences(of: " ", with: "\u{2581}")
        }

        return s
    }

    private static func isASCIIWhitespace(_ s: Unicode.Scalar) -> Bool {
        s == " " || s == "\t" || s == "\n" || s == "\r" || s == "\u{000C}"
    }

    private static func isNMTWhitespace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x0009, 0x000A, 0x000C, 0x000D, 0x0020,
             0x00A0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    private static func isNMTDroppedControl(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x0001...0x0008, 0x000B, 0x000E...0x001F,
             0x007F, 0x008F, 0x009F, 0x00AD,
             0x200B...0x200F, 0x2028, 0x2029, 0xFEFF:
            return true
        default:
            return false
        }
    }

    // MARK: - Unigram Viterbi DP (`unigram_model.cc`)

    private func encodeUnigram(_ normalized: String) -> [String] {
        let utf8 = Array(normalized.utf8)
        let len = utf8.count
        guard len > 0 else { return [] }

        // UTF-8 byte offsets of every Unicode scalar boundary [0, ..., len].
        var scalarOffsets: [Int] = []
        scalarOffsets.reserveCapacity(normalized.unicodeScalars.count + 1)
        var offset = 0
        for scalar in normalized.unicodeScalars {
            scalarOffsets.append(offset)
            offset += scalar.utf8.count
        }
        scalarOffsets.append(len)

        let unkScore = minNormalScore - Self.unkPenalty
        var bestScore = Array(repeating: -Float.infinity, count: len + 1)
        var bestPrevPos = Array(repeating: -1, count: len + 1)
        var bestPrevEntry = Array(repeating: -1, count: len + 1)
        var bestPrevIsUnk = Array(repeating: false, count: len + 1)
        bestScore[0] = 0.0

        let scalarCount = scalarOffsets.count - 1
        for si in 0..<scalarCount {
            let pos = scalarOffsets[si]
            let base = bestScore[pos]
            guard base.isFinite else { continue }
            let nextPos = scalarOffsets[si + 1]

            var hasSingleNode = false
            var nodeIdx = 0
            var end = pos
            while end < len {
                guard let nextNode = trie[nodeIdx].children[utf8[end]] else { break }
                nodeIdx = nextNode
                end += 1
                let entryIdx = trie[nodeIdx].entryIndex
                if entryIdx >= 0 {
                    if end == nextPos {
                        hasSingleNode = true
                    }
                    let entry = entries[entryIdx]
                    let pieceScore: Float = entry.type == .userDefined ? 0.0 : entry.score
                    let cand = base + pieceScore
                    // Strict `>` matches SentencePiece Lattice::Viterbi:
                    // earlier begin_pos (longer piece ending at `end`) wins ties.
                    if cand > bestScore[end] {
                        bestScore[end] = cand
                        bestPrevPos[end] = pos
                        bestPrevEntry[end] = entryIdx
                        bestPrevIsUnk[end] = false
                    }
                }
            }

            if !hasSingleNode {
                let cand = base + unkScore
                if cand > bestScore[nextPos] {
                    bestScore[nextPos] = cand
                    bestPrevPos[nextPos] = pos
                    bestPrevEntry[nextPos] = -1
                    bestPrevIsUnk[nextPos] = true
                }
            }
        }

        // Backtrace from len to 0.
        var spans: [(begin: Int, end: Int, entryIdx: Int, isUnk: Bool)] = []
        var cur = len
        while cur > 0 {
            let prev = bestPrevPos[cur]
            guard prev >= 0 else { break }
            spans.append((prev, cur, bestPrevEntry[cur], bestPrevIsUnk[cur]))
            cur = prev
        }
        spans.reverse()

        return emitSpans(spans, utf8: utf8)
    }

    private func emitSpans(
        _ spans: [(begin: Int, end: Int, entryIdx: Int, isUnk: Bool)],
        utf8: [UInt8]
    ) -> [String] {
        var out: [String] = []
        out.reserveCapacity(spans.count)
        var unkStart: Int?
        var unkEnd: Int = 0

        func flushUnk() {
            guard let start = unkStart else { return }
            out.append(String(decoding: utf8[start..<unkEnd], as: UTF8.self))
            unkStart = nil
        }

        for span in spans {
            if !span.isUnk {
                flushUnk()
                out.append(entries[span.entryIdx].piece)
            } else if spec.byteFallback {
                for bIdx in span.begin..<span.end {
                    let tok = Self.bytePieceToken(utf8[bIdx])
                    if bytePieces.contains(tok) {
                        flushUnk()
                        out.append(tok)
                    } else {
                        if unkStart == nil { unkStart = bIdx }
                        unkEnd = bIdx + 1
                    }
                }
            } else {
                if unkStart == nil { unkStart = span.begin }
                unkEnd = span.end
            }
        }
        flushUnk()
        return out
    }

    // MARK: - BPE (`bpe_model.cc`)

    private func encodeBPE(_ normalized: String) -> [String] {
        var symbols = normalized.unicodeScalars.map { String($0) }
        guard !symbols.isEmpty else { return [] }

        while symbols.count >= 2 {
            var bestIdx = -1
            var bestScore = -Float.infinity
            var bestMerged = ""
            for i in 0..<(symbols.count - 1) {
                let merged = symbols[i] + symbols[i + 1]
                if let score = normalScores[merged] {
                    if bestIdx < 0 || score > bestScore {
                        bestIdx = i
                        bestScore = score
                        bestMerged = merged
                    }
                }
            }
            guard bestIdx >= 0 else { break }
            symbols[bestIdx] = bestMerged
            symbols.remove(at: bestIdx + 1)
        }

        var out: [String] = []
        var unkAccum = ""
        func flushUnk() {
            if !unkAccum.isEmpty {
                out.append(unkAccum)
                unkAccum = ""
            }
        }
        for sym in symbols {
            if normalScores[sym] != nil || userDefinedPieces.contains(sym) {
                flushUnk()
                out.append(sym)
            } else if spec.byteFallback {
                for b in sym.utf8 {
                    let tok = Self.bytePieceToken(b)
                    if bytePieces.contains(tok) {
                        flushUnk()
                        out.append(tok)
                    } else {
                        unkAccum.append(contentsOf: String(decoding: [b], as: UTF8.self))
                    }
                }
            } else {
                unkAccum += sym
            }
        }
        flushUnk()
        return out
    }

    // MARK: - Char & Word fallback modes

    private func encodeChar(_ normalized: String) -> [String] {
        normalized.unicodeScalars.map { String($0) }
    }

    private func encodeWord(_ normalized: String) -> [String] {
        let marker: Character = "\u{2581}"
        if spec.escapeWhitespaces {
            var parts: [String] = []
            var cur = ""
            for ch in normalized {
                if ch == marker && !cur.isEmpty {
                    parts.append(cur)
                    cur = String(ch)
                } else {
                    cur.append(ch)
                }
            }
            if !cur.isEmpty { parts.append(cur) }
            return parts
        }
        return normalized.split(separator: " ").map(String.init)
    }

    private static let hexDigits: [Character] = Array("0123456789ABCDEF")

    private static func bytePieceToken(_ byte: UInt8) -> String {
        let hi = hexDigits[Int(byte >> 4)]
        let lo = hexDigits[Int(byte & 0x0F)]
        return "<0x\(hi)\(lo)>"
    }
}
