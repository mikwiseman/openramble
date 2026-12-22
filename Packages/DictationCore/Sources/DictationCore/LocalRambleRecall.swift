import Foundation

/// Single timed word span inside a dictation or meeting transcript.
public struct WordTimeSpan: Codable, Sendable, Equatable {
    public let word: String
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval

    public init(word: String, startSeconds: TimeInterval, endSeconds: TimeInterval) {
        self.word = word
        self.startSeconds = max(0, startSeconds)
        self.endSeconds = max(self.startSeconds, endSeconds)
    }

    public init(from asrWord: ASRResult.Word) {
        self.init(word: asrWord.text, startSeconds: asrWord.start, endSeconds: asrWord.end)
    }
}

/// Indexable dictation, voice note, or meeting transcript for local semantic recall.
public struct RecallDocument: Codable, Sendable, Equatable, Identifiable {
    public enum SourceKind: String, Codable, Sendable, Equatable, CaseIterable {
        case dictation
        case meeting
        case voiceNote
    }

    public let id: UUID
    public let kind: SourceKind
    public let title: String?
    public let createdAt: Date
    public let durationSeconds: TimeInterval
    public let text: String
    public let wordSpans: [WordTimeSpan]
    public let audioReference: String?

    public init(
        id: UUID = UUID(),
        kind: SourceKind,
        title: String? = nil,
        createdAt: Date,
        durationSeconds: TimeInterval,
        text: String,
        wordSpans: [WordTimeSpan] = [],
        audioReference: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.durationSeconds = max(0, durationSeconds)
        self.text = text
        self.wordSpans = wordSpans
        self.audioReference = audioReference
    }
}

/// Clickable `[mm:ss]` audio citation chip linking a recall result directly to
/// the exact audio timestamp where the matched phrase was spoken.
public struct AudioCitationChip: Codable, Sendable, Equatable {
    public let documentID: UUID
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval
    public let formattedTimestamp: String
    public let excerpt: String
    public let audioReference: String?

    public init(
        documentID: UUID,
        startSeconds: TimeInterval,
        endSeconds: TimeInterval,
        formattedTimestamp: String,
        excerpt: String,
        audioReference: String?
    ) {
        self.documentID = documentID
        self.startSeconds = max(0, startSeconds)
        self.endSeconds = max(self.startSeconds, endSeconds)
        self.formattedTimestamp = formattedTimestamp
        self.excerpt = excerpt
        self.audioReference = audioReference
    }
}

/// Ranked recall hit carrying exact BM25, semantic n-gram cosine, and audio citation chips.
public struct RecallHit: Sendable, Equatable {
    public let documentID: UUID
    public let kind: RecallDocument.SourceKind
    public let title: String?
    public let createdAt: Date
    public let score: Double
    public let bm25Score: Double
    public let ngramCosineScore: Double
    public let citations: [AudioCitationChip]

    public init(
        documentID: UUID,
        kind: RecallDocument.SourceKind,
        title: String?,
        createdAt: Date,
        score: Double,
        bm25Score: Double,
        ngramCosineScore: Double,
        citations: [AudioCitationChip]
    ) {
        self.documentID = documentID
        self.kind = kind
        self.title = title
        self.createdAt = createdAt
        self.score = score
        self.bm25Score = bm25Score
        self.ngramCosineScore = ngramCosineScore
        self.citations = citations
    }
}

/// Fast, strictly offline hybrid BM25 + hashed character 3/4-gram semantic
/// recall index across dictations and meetings with exact `[mm:ss]` audio citations.
///
/// Works identically across English, Russian (Cyrillic), and European scripts
/// with Unicode case + diacritic folding and deterministic FNV-1a projection.
public struct LocalRambleRecallIndex: Sendable {
    private static let vectorDimension = 2_048
    private static let bm25K1 = 1.5
    private static let bm25B = 0.75
    private static let minimumCosineThreshold = 0.16

    private struct IndexedEntry: Sendable {
        let document: RecallDocument
        let tokenCount: Int
        let termFrequencies: [String: Int]
        let normalizedNgramVector: [Int: Double]
        let normalizedWordSpans: [String]
    }

    private var entriesByID: [UUID: IndexedEntry] = [:]
    private var documentFrequency: [String: Int] = [:]
    private var totalTokenLength: Int = 0

    public init(documents: [RecallDocument] = []) {
        for document in documents {
            upsert(document)
        }
    }

    public var documentCount: Int {
        entriesByID.count
    }

    public mutating func upsert(_ document: RecallDocument) {
        if entriesByID[document.id] != nil {
            remove(id: document.id)
        }

        let searchableText = [document.title, document.text]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let tokens = Self.tokenize(searchableText)
        var tf: [String: Int] = [:]
        for token in tokens {
            tf[token, default: 0] += 1
        }
        let vector = Self.hashedNgramVector(for: tokens)
        let normalizedSpans = document.wordSpans.map { Self.normalizeWord($0.word) }

        let entry = IndexedEntry(
            document: document,
            tokenCount: tokens.count,
            termFrequencies: tf,
            normalizedNgramVector: vector,
            normalizedWordSpans: normalizedSpans
        )
        entriesByID[document.id] = entry
        totalTokenLength += tokens.count
        for uniqueToken in tf.keys {
            documentFrequency[uniqueToken, default: 0] += 1
        }
    }

    public mutating func remove(id: UUID) {
        guard let removed = entriesByID.removeValue(forKey: id) else { return }
        totalTokenLength = max(0, totalTokenLength - removed.tokenCount)
        for uniqueToken in removed.termFrequencies.keys {
            if let count = documentFrequency[uniqueToken] {
                if count <= 1 {
                    documentFrequency.removeValue(forKey: uniqueToken)
                } else {
                    documentFrequency[uniqueToken] = count - 1
                }
            }
        }
    }

    public func search(
        query: String,
        limit: Int = 10,
        maxCitationsPerHit: Int = 3
    ) -> [RecallHit] {
        guard limit > 0, !entriesByID.isEmpty else { return [] }
        let queryTokens = Self.tokenize(query)
        guard !queryTokens.isEmpty else { return [] }

        let uniqueQueryTokens = Array(Set(queryTokens))
        let queryVector = Self.hashedNgramVector(for: queryTokens)
        let queryNgrams = Self.characterNgramSet(for: queryTokens)

        let docCount = Double(entriesByID.count)
        let avgDocLen = max(1.0, Double(totalTokenLength) / docCount)

        var rawHits: [(entry: IndexedEntry, bm25: Double, cosine: Double)] = []
        rawHits.reserveCapacity(entriesByID.count)

        for entry in entriesByID.values {
            let docLen = Double(max(1, entry.tokenCount))
            var bm25 = 0.0
            for token in uniqueQueryTokens {
                guard let tf = entry.termFrequencies[token], tf > 0 else { continue }
                let df = Double(documentFrequency[token] ?? 0)
                let idf = log(1.0 + (docCount - df + 0.5) / (df + 0.5))
                let tfDouble = Double(tf)
                let denom = tfDouble + Self.bm25K1 * (1.0 - Self.bm25B + Self.bm25B * (docLen / avgDocLen))
                bm25 += idf * (tfDouble * (Self.bm25K1 + 1.0)) / denom
            }

            let cosine = Self.sparseCosine(queryVector, entry.normalizedNgramVector)
            if bm25 > 0 || cosine >= Self.minimumCosineThreshold {
                rawHits.append((entry, bm25, cosine))
            }
        }

        guard !rawHits.isEmpty else { return [] }
        let maxBM25 = rawHits.map(\.bm25).max() ?? 1.0

        let scored = rawHits.map { item in
            let normalizedBM25 = maxBM25 > 0 ? (item.bm25 / maxBM25) : 0
            let combined = (item.bm25 > 0)
                ? (0.65 * normalizedBM25 + 0.35 * item.cosine)
                : (0.45 * item.cosine)
            return (entry: item.entry, bm25: item.bm25, cosine: item.cosine, score: combined)
        }

        // The places in the text are looked for only in what is returned: most
        // of a long history matches a common word a little.
        return scored
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
                return lhs.entry.document.createdAt > rhs.entry.document.createdAt
            }
            .prefix(limit)
            .map { item in
                RecallHit(
                    documentID: item.entry.document.id,
                    kind: item.entry.document.kind,
                    title: item.entry.document.title,
                    createdAt: item.entry.document.createdAt,
                    score: item.score,
                    bm25Score: item.bm25,
                    ngramCosineScore: item.cosine,
                    citations: Self.extractCitations(
                        for: item.entry,
                        queryTokens: Set(uniqueQueryTokens),
                        queryNgrams: queryNgrams,
                        maxCitations: max(0, maxCitationsPerHit)
                    )
                )
            }
    }

    /// Formats a compact citation-annotated local summary for a recall query.
    public func answerSummary(for query: String, limit: Int = 5) -> String {
        Self.summary(of: search(query: query, limit: limit, maxCitationsPerHit: 2))
    }

    /// The same summary for takes that are already found.
    public static func summary(of hits: [RecallHit]) -> String {
        guard !hits.isEmpty else { return "" }
        var lines: [String] = []
        for hit in hits {
            let label = hit.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let heading = (label?.isEmpty == false) ? label! : hit.kind.rawValue.capitalized
            if let primary = hit.citations.first {
                lines.append("- **\(heading)** \(primary.formattedTimestamp): \(primary.excerpt)")
            } else {
                lines.append("- **\(heading)**")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Citation extraction

    private static func extractCitations(
        for entry: IndexedEntry,
        queryTokens: Set<String>,
        queryNgrams: Set<String>,
        maxCitations: Int
    ) -> [AudioCitationChip] {
        guard maxCitations > 0 else { return [] }
        let doc = entry.document

        if !doc.wordSpans.isEmpty {
            return extractWordSpanCitations(
                document: doc,
                normalizedWords: entry.normalizedWordSpans,
                queryTokens: queryTokens,
                queryNgrams: queryNgrams,
                maxCitations: maxCitations
            )
        }

        // Fallback when word-level timestamps are unavailable: find best sentence
        // and map its relative offset onto `durationSeconds`.
        let sentences = splitSentencesWithOffsets(doc.text)
        guard !sentences.isEmpty else { return [] }
        let totalLength = max(1, doc.text.count)

        let scoredSentences = sentences.compactMap { piece -> (text: String, offset: Int, score: Double)? in
            let tokens = tokenize(piece.text)
            let score = overlapScore(tokens: tokens, queryTokens: queryTokens, queryNgrams: queryNgrams)
            return score > 0 ? (piece.text, piece.charOffset, score) : nil
        }.sorted { $0.score > $1.score }

        return scoredSentences.prefix(maxCitations).map { match in
            let ratio = Double(match.offset) / Double(totalLength)
            let start = doc.durationSeconds * ratio
            let end = min(doc.durationSeconds, start + 5.0)
            return AudioCitationChip(
                documentID: doc.id,
                startSeconds: start,
                endSeconds: end,
                formattedTimestamp: "[\(MomentFlag.formatTimestamp(start))]",
                excerpt: trimmedExcerpt(match.text),
                audioReference: doc.audioReference
            )
        }
    }

    private static func extractWordSpanCitations(
        document: RecallDocument,
        normalizedWords: [String],
        queryTokens: Set<String>,
        queryNgrams: Set<String>,
        maxCitations: Int
    ) -> [AudioCitationChip] {
        var candidateAnchors: [(index: Int, score: Double)] = []
        for idx in normalizedWords.indices {
            let word = normalizedWords[idx]
            guard !word.isEmpty else { continue }
            var score = 0.0
            if queryTokens.contains(word) {
                score = 2.0
            } else if word.count >= 3 {
                let wordNgrams = characterNgramSet(for: [word])
                let shared = wordNgrams.intersection(queryNgrams).count
                if shared >= 2 {
                    score = Double(shared) / Double(max(1, wordNgrams.count))
                }
            }
            if score > 0.35 {
                candidateAnchors.append((idx, score))
            }
        }

        guard !candidateAnchors.isEmpty else { return [] }
        // Sort by relevance, breaking ties by earliest occurrence so citations point cleanly to the first hit.
        candidateAnchors.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.05 { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }

        var selected: [AudioCitationChip] = []
        var chosenTimes: [TimeInterval] = []
        let spans = document.wordSpans

        for anchor in candidateAnchors {
            if selected.count >= maxCitations { break }
            let anchorStart = spans[anchor.index].startSeconds
            if chosenTimes.contains(where: { abs($0 - anchorStart) < 8.0 }) {
                continue
            }
            chosenTimes.append(anchorStart)

            let windowStart = max(0, anchor.index - 4)
            let windowEnd = min(spans.count - 1, anchor.index + 6)
            let excerpt = spans[windowStart...windowEnd].map(\.word).joined(separator: " ")
            let endTime = spans[windowEnd].endSeconds
            selected.append(AudioCitationChip(
                documentID: document.id,
                startSeconds: anchorStart,
                endSeconds: max(anchorStart, endTime),
                formattedTimestamp: "[\(MomentFlag.formatTimestamp(anchorStart))]",
                excerpt: trimmedExcerpt(excerpt),
                audioReference: document.audioReference
            ))
        }

        return selected
    }

    // MARK: - Multilingual normalization & deterministic hashing

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func normalizeWord(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }

    private static func tokenize(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
        return folded
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 2 }
    }

    private static func characterNgramSet(for tokens: [String]) -> Set<String> {
        var set = Set<String>()
        for token in tokens {
            let chars = Array(token)
            if chars.count <= 3 {
                set.insert(token)
                continue
            }
            for i in 0...(chars.count - 3) {
                set.insert(String(chars[i..<(i + 3)]))
            }
            if chars.count >= 4 {
                for i in 0...(chars.count - 4) {
                    set.insert(String(chars[i..<(i + 4)]))
                }
            }
        }
        return set
    }

    private static func hashedNgramVector(for tokens: [String]) -> [Int: Double] {
        var counts: [Int: Double] = [:]
        for token in tokens {
            let chars = Array(token)
            if chars.count <= 3 {
                let bucket = fnv1aBucket(token)
                counts[bucket, default: 0] += 1.0
                continue
            }
            for i in 0...(chars.count - 3) {
                let gram = String(chars[i..<(i + 3)])
                counts[fnv1aBucket(gram), default: 0] += 1.0
            }
            if chars.count >= 4 {
                for i in 0...(chars.count - 4) {
                    let gram = String(chars[i..<(i + 4)])
                    counts[fnv1aBucket(gram), default: 0] += 1.25
                }
            }
        }
        let norm = sqrt(counts.values.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return [:] }
        return counts.mapValues { $0 / norm }
    }

    /// Deterministic FNV-1a 64-bit hash into `0..<vectorDimension` (never process-randomized).
    private static func fnv1aBucket(_ gram: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in gram.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(vectorDimension))
    }

    private static func sparseCosine(_ lhs: [Int: Double], _ rhs: [Int: Double]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let (smaller, larger) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        var dot = 0.0
        for (bucket, value) in smaller {
            if let other = larger[bucket] {
                dot += value * other
            }
        }
        return max(0, min(1, dot))
    }

    private static func overlapScore(
        tokens: [String],
        queryTokens: Set<String>,
        queryNgrams: Set<String>
    ) -> Double {
        guard !tokens.isEmpty else { return 0 }
        let tokenSet = Set(tokens)
        let exactMatches = Double(tokenSet.intersection(queryTokens).count)
        let ngramMatches = Double(characterNgramSet(for: tokens).intersection(queryNgrams).count)
        let ngramRatio = queryNgrams.isEmpty ? 0 : (ngramMatches / Double(queryNgrams.count))
        return exactMatches * 2.0 + ngramRatio
    }

    private static func splitSentencesWithOffsets(_ text: String) -> [(text: String, charOffset: Int)] {
        let chars = Array(text)
        var result: [(String, Int)] = []
        var current = ""
        var startOffset = 0
        for idx in chars.indices {
            let ch = chars[idx]
            if current.isEmpty && ch.isWhitespace {
                startOffset = idx + 1
                continue
            }
            if ch == "\n" {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { result.append((piece, startOffset)) }
                current = ""
                startOffset = idx + 1
                continue
            }
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                let isBoundary = (idx + 1 == chars.count) || chars[idx + 1].isWhitespace
                if isBoundary {
                    let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { result.append((piece, startOffset)) }
                    current = ""
                    startOffset = idx + 1
                }
            }
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            result.append((remainder, startOffset))
        }
        return result
    }

    private static func trimmedExcerpt(_ text: String, maxChars: Int = 140) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > maxChars else { return clean }
        return String(clean.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
