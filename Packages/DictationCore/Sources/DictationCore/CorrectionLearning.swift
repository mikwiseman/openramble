import Foundation

/// Dictionary training for editing the last dictation.
///
/// The editing surface is the application's own window: we do not read other people's
/// applications and do not monitor the keyboard, so the only honest signal is
/// text that the person corrected from us himself. Word by word diff turns edit
/// candidates for replacement.
///
/// The filter is intentionally conservative. Only the pair with the right side studies
/// carries **signal of the term**: a change of writing (“post gerz” → “Postgres”) or
/// brand register (“github” → “GitHub”). Everything else is more of a speech edit
/// (“quickly” → “faster”, “the file” → “a file”), and learning it would mean silently
/// replace the person’s words in the following dictations.
public enum CorrectionLearning {
    /// How many replacements can come out of one edit.
    ///
    /// Editing a dictation is a few terms. When there is more steam in front of us
    /// not an edit, but a different text: inserted translation, rewritten paragraph. From
    /// nothing like this can be taught - not because some of the pairs are bad, but because
    /// what to establish at once dozens of silent rules for future dictations
    /// irreversible, but to say “there is nothing to learn” and ask to correct the terms
    /// in smaller portions - no. Measurement: editing-substitution of 200 words gave
    /// 200 replacements at once.
    static let maximumProposalsPerCorrection = 5

    /// Above how many words an edit is not considered at all.
    ///
    /// The diff is an LCS table of `original × edited` cells, and it is built on
    /// the MainActor right after the insertion - while the person is still typing.
    /// Measurement before the ceiling: 2000 words - 0.92 s and 31 MB, 4000 - 3.36 s
    /// and 125 MB, 6000 - 7.50 s and 282 MB. The application beach-balled in the
    /// middle of the work.
    ///
    /// `maximumProposalsPerCorrection` did not limit anything here: it is applied
    /// to the finished diff, that is, after the entire table has been paid for.
    /// And by the same doctrine, an edit of hundreds of words is not an edit of
    /// terms - it would be thrown away at the end anyway. So we say “there is
    /// nothing to learn” before the work, not after it.
    ///
    /// Four hundred is a dictation of a couple of paragraphs, more than any real
    /// term correction, and it costs about 40 ms and 1.3 MB - a bearable price
    /// for the MainActor. The table remains two-dimensional: the traceback reads
    /// it entirely, and two rows are not enough for that.
    static let maximumWordsPerCorrection = 400

    /// Suggest replacements for edits. It doesn't save anything - it only offers.
    ///
    /// `protecting` - protected spans of the source text. Of these, proposals are not
    /// never built: path, flag or contents of backticks a person rules as
    /// code, not as a term, and turn such an edit into a silent rule
    /// Future dictations are not allowed. An empty list is the same behavior.
    public static func propose(
        original: String,
        edited: String,
        existing: [DictionaryReplacement] = [],
        protecting spans: [ProtectedSpan] = []
    ) -> [DictionaryReplacement] {
        let originalTokens = wordTokens(from: original)
        let originalWords = originalTokens.map(\.word)
        let editedWords = words(from: edited)
        guard !originalWords.isEmpty, !editedWords.isEmpty else { return [] }
        // The ceiling is checked before the diff, and not after it: the whole
        // point is not to build a table that will be thrown away anyway.
        guard originalWords.count <= maximumWordsPerCorrection,
              editedWords.count <= maximumWordsPerCorrection else { return [] }

        let known = Set(existing.map { $0.spoken.lowercased() })
        let protectedWords = Set(
            spans.flatMap { words(from: $0.text) }.map { $0.lowercased() }
        )
        var seen = Set<String>()
        var proposals: [DictionaryReplacement] = []

        for pair in substitutions(from: originalWords, to: editedWords) {
            let origSlice = Array(originalWords[pair.origRange])
            let editSlice = Array(editedWords[pair.editRange])
            guard origSlice != editSlice,
                  !isGluedOrContained(original: origSlice, edited: editSlice),
                  looksLikeTerm(spoken: origSlice, written: editSlice),
                  let (spoken, written) = resolvePair(
                      pair, original: original, tokens: originalTokens, edited: editSlice, protectedWords: protectedWords
                  ),
                  !known.contains(spoken.lowercased()),
                  !words(from: spoken).contains(where: { protectedWords.contains($0.lowercased()) }),
                  seen.insert("\(spoken.lowercased())\u{0}\(written)").inserted else { continue }
            // Terms from the edit are not written in Latin - just like in the starter
            // set: the inflected stem would invent matches.
            proposals.append(DictionaryReplacement(spoken: spoken, written: written, inflects: false))
        }
        guard proposals.count <= maximumProposalsPerCorrection else { return [] }
        return proposals
    }

    // MARK: - Diff

    private struct WordToken {
        let word: String
        let range: Range<String.Index>
    }

    private struct Substitution {
        let origRange: Range<Int>
        let editRange: Range<Int>
    }

    /// Pairs “replaced piece → what was replaced with” according to LCS alignment of words.
    ///
    /// Insertions and deletions do not generate replacements: replacement is when both
    /// there is something on the sides. Pieces longer than three words are discarded: this is already
    /// a rewritten sentence, not an edit of a term.
    private static func substitutions(
        from original: [String],
        to edited: [String]
    ) -> [Substitution] {
        let table = lcsTable(original.map { $0.lowercased() }, edited.map { $0.lowercased() })
        var result: [Substitution] = []
        var i = original.count
        var j = edited.count
        var pendingOrig: [Int] = []
        var pendingEdit: [Int] = []

        func flush() {
            defer {
                pendingOrig = []
                pendingEdit = []
            }
            guard !pendingOrig.isEmpty, !pendingEdit.isEmpty else { return }
            guard pendingOrig.count <= 3, pendingEdit.count <= 3 else { return }
            result.append(
                Substitution(
                    origRange: pendingOrig.last!..<(pendingOrig.first! + 1),
                    editRange: pendingEdit.last!..<(pendingEdit.first! + 1)
                )
            )
        }

        while i > 0 || j > 0 {
            if i > 0, j > 0, original[i - 1].lowercased() == edited[j - 1].lowercased(),
               original[i - 1] == edited[j - 1] {
                flush()
                i -= 1
                j -= 1
            } else if i > 0, j > 0,
                      original[i - 1].lowercased() == edited[j - 1].lowercased() {
                // The word is the same, but the case is different - this is also an edit.
                pendingOrig.append(i - 1)
                pendingEdit.append(j - 1)
                i -= 1
                j -= 1
            } else if j > 0, i == 0 || table[i][j - 1] >= table[i - 1][j] {
                pendingEdit.append(j - 1)
                j -= 1
            } else {
                pendingOrig.append(i - 1)
                i -= 1
            }
        }
        flush()
        return result.reversed()
    }

    private static func lcsTable(_ a: [String], _ b: [String]) -> [[Int]] {
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...max(1, a.count) where !a.isEmpty {
            for j in 1...max(1, b.count) where !b.isEmpty {
                table[i][j] = a[i - 1] == b[j - 1]
                    ? table[i - 1][j - 1] + 1
                    : max(table[i - 1][j], table[i][j - 1])
            }
        }
        return table
    }

    // MARK: - Filters

    private static func words(from text: String) -> [String] { wordTokens(from: text).map(\.word) }

    private static func wordTokens(from text: String) -> [WordToken] {
        var result: [WordToken] = []
        var i = text.startIndex
        let isChar: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "-" }
        while i < text.endIndex {
            while i < text.endIndex, !isChar(text[i]) { i = text.index(after: i) }
            guard i < text.endIndex else { break }
            let start = i
            while i < text.endIndex, isChar(text[i]) { i = text.index(after: i) }
            result.append(WordToken(word: String(text[start..<i]), range: start..<i))
        }
        return result
    }

    private static func isGluedOrContained(original: [String], edited: [String]) -> Bool {
        let origLow = original.map { $0.lowercased() }, editLow = edited.map { $0.lowercased() }
        if edited.count > original.count,
           (0...(editLow.count - origLow.count)).contains(where: { editLow[$0..<($0 + origLow.count)].elementsEqual(origLow) }) {
            return true
        }
        guard edited.count == 1 else { return false }
        let glued = edited[0]
        if original.count >= 2, original.joined() == glued { return true }
        if let head = original.first, glued.count > head.count, glued.hasPrefix(head) {
            let tail = glued.dropFirst(head.count)
            return tail.first?.isUppercase == true && tail.dropFirst().contains(where: \.isLowercase)
        }
        return false
    }

    private static func resolvePair(
        _ pair: Substitution, original: String, tokens: [WordToken], edited: [String], protectedWords: Set<String>
    ) -> (String, String)? {
        let origSlice = tokens[pair.origRange].map(\.word)
        let spoken = origSlice.joined(separator: " "), written = edited.joined(separator: " ")
        if origSlice.count > 1 { return origSlice.allSatisfy(LittleWords.isLittle) ? nil : (spoken, written) }

        let word = origSlice[0], idx = pair.origRange.lowerBound
        let sameClause: (Int, Int) -> Bool = {
            original[tokens[$0].range.upperBound..<tokens[$1].range.lowerBound].allSatisfy(\.isWhitespace)
        }
        let normLeft: (Int) -> String = { leftIdx in
            let w = tokens[leftIdx].word
            return (leftIdx == 0 && w.first?.isUppercase == true && w.dropFirst().allSatisfy(\.isLowercase)
                    && (LittleWords.isLittle(w) || isOrdinaryWord(w))) ? w.lowercased() : w
        }
        if LittleWords.isLittle(word) {
            guard idx > 0, sameClause(idx - 1, idx),
                  LittleWords.allowsMatch(spoken: word, written: written, in: original, range: tokens[idx].range) else { return nil }
            let left = normLeft(idx - 1)
            return ("\(left) \(word)", "\(left) \(written)")
        }
        guard isOrdinaryWord(word) else { return (spoken, written) }
        if word.lowercased() == written.lowercased(),
           written.contains(where: \.isLowercase), written.dropFirst().contains(where: \.isUppercase) {
            return (spoken, written)
        }
        let ok: (Int) -> Bool = { !LittleWords.isLittle(tokens[$0].word) && !protectedWords.contains(tokens[$0].word.lowercased()) }
        if idx + 1 < tokens.count, sameClause(idx, idx + 1), ok(idx + 1) {
            return ("\(word) \(tokens[idx + 1].word)", "\(written) \(tokens[idx + 1].word)")
        }
        if idx > 0, sameClause(idx - 1, idx), ok(idx - 1) {
            let left = normLeft(idx - 1)
            return ("\(left) \(word)", "\(left) \(written)")
        }
        return nil
    }

    private static func isOrdinaryWord(_ word: String) -> Bool {
        guard word.count >= 3, word.allSatisfy(\.isLetter) else { return false }
        let low = word.lowercased()
        if low.unicodeScalars.allSatisfy({ (0x61...0x7A).contains($0.value) }) { return EnglishWords.common.contains(low) }
        let folded = low.replacing("ё", with: "е")
        guard folded.unicodeScalars.allSatisfy({ (0x0430...0x044F).contains($0.value) }) else { return false }
        let letters = Array(folded.utf16)
        return !RussianBrands.known.contains(letters) && RussianWords.common.has(letters[...])
    }

    private static func looksLikeTerm(spoken: [String], written: [String]) -> Bool {
        let joined = written.joined(separator: " ")
        if written.contains(where: { $0.dropFirst().contains(where: \.isUppercase) }),
           joined.filter(\.isLetter).count >= 2 { return true }
        if written.count >= 2, written.allSatisfy({ $0.first?.isUppercase == true }),
           spoken.contains(where: { $0.first?.isLowercase == true }),
           written.contains(where: { !isOrdinaryWord($0) && !LittleWords.isLittle($0) }) { return true }
        guard joined.filter({ $0.isLetter && $0.isASCII }).count >= 2 else { return false }
        return !spoken.joined().contains { $0.isLetter && $0.isASCII } && joined.contains { $0.isLetter && $0.isASCII }
    }
}
