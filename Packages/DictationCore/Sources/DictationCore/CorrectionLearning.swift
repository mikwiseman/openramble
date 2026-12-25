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
        let tokens = original.split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        let originalWords = tokens.map(String.init)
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
            var spoken = pair.original.joined(separator: " ")
            var written = pair.edited.joined(separator: " ")
            guard spoken.lowercased() != written.lowercased() || spoken != written else {
                continue
            }
            guard looksLikeTerm(spoken: spoken, written: written) else { continue }
            if LittleWords.isLittle(spoken) {
                // Keep the context that justified this edit. Never turn a
                // correction of "an I model" into a rule for every "I".
                let index = pair.start
                let word = tokens[index]
                guard index > 0, LittleWords.allowsMatch(
                    spoken: spoken, written: written, in: original, range: word.startIndex..<word.endIndex
                ) else { continue }
                var left = originalWords[index - 1]
                guard !protectedWords.contains(left.lowercased()),
                      original[tokens[index - 1].endIndex..<word.startIndex].allSatisfy(\.isWhitespace) else { continue }
                if index == 1, LittleWords.isLittle(left), left.dropFirst().allSatisfy(\.isLowercase) {
                    left = left.lowercased()
                }
                spoken = "\(left) \(spoken)"
                written = "\(left) \(written)"
            }
            guard !known.contains(spoken.lowercased()) else { continue }
            // At least one word from the protected piece - the sentence is discarded
            // entirely: editing inside the code does not make the term.
            guard !pair.original.contains(where: { protectedWords.contains($0.lowercased()) }) else {
                continue
            }
            // The same pair can appear twice in the text (“open
            // sentry and close sentry"). The second copy in the dictionary is nothing
            // adds, but a person would have to delete it on a separate line.
            guard seen.insert("\(spoken.lowercased())\u{0}\(written)").inserted else { continue }
            // Terms from the edit are not written in Latin - just like in the starter
            // set: the inflected stem would invent matches.
            proposals.append(DictionaryReplacement(spoken: spoken, written: written, inflects: false))
        }
        guard proposals.count <= maximumProposalsPerCorrection else { return [] }
        return proposals
    }

    // MARK: - Diff

    private struct Substitution {
        let start: Int
        let original: [String]
        let edited: [String]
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
        var pendingOriginal: [String] = []
        var pendingEdited: [String] = []

        func flush() {
            defer {
                pendingOriginal = []
                pendingEdited = []
            }
            guard !pendingOriginal.isEmpty, !pendingEdited.isEmpty else { return }
            guard pendingOriginal.count <= 3, pendingEdited.count <= 3 else { return }
            result.append(
                Substitution(
                    start: i,
                    original: pendingOriginal.reversed(),
                    edited: pendingEdited.reversed()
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
                pendingOriginal.append(original[i - 1])
                pendingEdited.append(edited[j - 1])
                i -= 1
                j -= 1
            } else if j > 0, i == 0 || table[i][j - 1] >= table[i - 1][j] {
                pendingEdited.append(edited[j - 1])
                j -= 1
            } else {
                pendingOriginal.append(original[i - 1])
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

    private static func words(from text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
    }

    /// Does the correction look like the term for which the dictionary was created?
    ///
    /// You cannot check only the Latin alphabet on the right: in a text that is entirely
    /// in Latin, this sign does not mean anything, and the usual editing of speech
    /// would pass for the term. Measurement: “please send me the file” → “…a file”
    /// gave the replacement “the” → “a”, after which each subsequent dictation
    /// silently turned “The report is on the desk” into “A report is on a desk.”
    ///
    /// Therefore, a signal is considered not to be the presence of the Latin alphabet, but its appearance where
    /// it was not there, or a register that a regular word does not have:
    ///
    /// 1. **Change of writing** - there is no Latin on the left, there is on the right. Exactly that
    /// what the term looks like when heard in Cyrillic: “post gerz” → “Postgres”.
    /// 2. **Brand register** - capital not at the beginning of the word: “GitHub”, “macOS”,
    /// "API". Capitalizing only the first letter is not considered a signal: it
    /// is indistinguishable from the beginning of a sentence, and pairs like
    /// “The” → “the” together with its opposite “the” → “The”.
    ///
    /// One Latin letter is not enough for the term: “world” → “a” formally replaces
    /// writing, but as a replacement throughout the text it is too expensive.
    ///
    /// The brand register is not a Latin privilege. A Russian abbreviation or
    /// brand has it too ("\u{0420}\u{0416}\u{0414}", "\u{0412}\u{041A}\u{043E}\u{043D}\u{0442}\u{0430}\u{043A}\u{0442}\u{0435}"), and counting only Latin letters
    /// meant such a correction taught the dictionary nothing. A capital at the
    /// start of a word is still no signal in either alphabet.
    private static func looksLikeTerm(spoken: String, written: String) -> Bool {
        let hasBrandRegister = words(from: written).contains { word in
            word.dropFirst().contains { $0.isUppercase }
        }
        if hasBrandRegister, written.filter({ $0.isLetter }).count >= 2 { return true }

        guard written.filter({ $0.isLetter && $0.isASCII }).count >= 2 else { return false }

        let spokenHasLatin = spoken.contains { $0.isLetter && $0.isASCII }
        let writtenHasLatin = written.contains { $0.isLetter && $0.isASCII }
        return !spokenHasLatin && writtenHasLatin
    }
}
