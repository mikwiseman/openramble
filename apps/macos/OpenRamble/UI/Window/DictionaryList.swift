import DictationCore
import Foundation

// The rules of the dictionary's page, without a view. Two stores are behind it:
// words that Ramble listens for and spells the person's way, and texts it writes
// for a short phrase. The person sees one list and one form.

// MARK: - Which of the two an entry is

enum DictionaryKind: Equatable {
    /// `DictionaryReplacement`. It also helps the speech model to hear the word,
    /// takes endings, and is found when it sounds almost the same. All of that
    /// is right for a name and wrong for an address.
    case word
    /// `VoiceSnippet`. Written letter for letter, after everything else.
    case text

    init(said: String, written: String) {
        self = Self.isText(said: DictionaryDraft.trimmed(said), written: DictionaryDraft.trimmed(written)) ? .text : .word
    }

    private static func isText(said: String, written: String) -> Bool {
        guard !said.isEmpty, said.compare(written, options: .caseInsensitive) != .orderedSame else { return false }
        // Clean-up would change these, and nobody says them as they are written.
        if written.contains(where: \.isNewline) || written.contains("://") || written.contains("@") { return true }
        // "post gress" for Postgres, "node js" for Node.js: a spelling.
        if soundsAlike(said, written) { return false }
        if wordCount(written) > wordCount(said) { return true }
        if written.hasPrefix("/") || written.hasPrefix("~/") { return true }
        if let last = written.last, ".!?…".contains(last), wordCount(written) > 1 { return true }
        return hasInnerDot(written)
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// `docs.example.com/start` has a dot between two letters.
    private static func hasInnerDot(_ text: String) -> Bool {
        let letters = Array(text)
        guard letters.count > 2 else { return false }
        return (1..<(letters.count - 1)).contains { place in
            letters[place] == "." && letters[place - 1].isLetter && letters[place + 1].isLetter
        }
    }

    /// Whether the two are one word in two spellings, in any alphabet: at most
    /// half of the letters differ.
    static func soundsAlike(_ one: String, _ other: String) -> Bool {
        let first = letters(one), second = letters(other)
        let longer = max(first.count, second.count)
        guard !first.isEmpty, !second.isEmpty, longer <= 40 else { return false }
        return distance(first, second) * 2 <= longer
    }

    private static func letters(_ text: String) -> [Character] {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let plain = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return Array(plain.lowercased()).filter { $0.isLetter || $0.isNumber }
    }

    /// How many letters have to be changed, added or taken away.
    private static func distance(_ one: [Character], _ other: [Character]) -> Int {
        var row = Array(0...other.count)
        for (line, letter) in one.enumerated() {
            var corner = row[0]
            row[0] = line + 1
            for (place, candidate) in other.enumerated() {
                let change = corner + (letter == candidate ? 0 : 1)
                corner = row[place + 1]
                row[place + 1] = min(change, min(corner, row[place]) + 1)
            }
        }
        return row[other.count]
    }
}

// MARK: - The form

/// What stands in the two fields.
struct DictionaryDraft: Equatable {
    var said = ""
    var written = ""

    enum Advice: Equatable {
        /// Both fields are empty.
        case empty
        /// It is known what is said and not what to write.
        case needsWritten
        /// A long text needs a phrase that calls it.
        case needsSaid
        /// Only the spelling: Ramble listens for the word and writes it so.
        case listens
        /// The dictionary has exactly this.
        case isThere
        /// What is said writes something else now.
        case changes(from: String)
        case ready

        var canAdd: Bool {
            switch self {
            case .listens, .changes, .ready: true
            case .empty, .needsWritten, .needsSaid, .isThere: false
            }
        }
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var cleanSaid: String { Self.trimmed(said) }
    var cleanWritten: String { Self.trimmed(written) }

    /// What is heard: a word that has only a spelling is said as it is written.
    var heard: String { cleanSaid.isEmpty ? cleanWritten : cleanSaid }

    var kind: DictionaryKind { DictionaryKind(said: said, written: written) }

    func advice(words: [DictionaryReplacement], texts: [VoiceSnippet]) -> Advice {
        guard !cleanWritten.isEmpty else { return cleanSaid.isEmpty ? .empty : .needsWritten }
        if cleanSaid.isEmpty, cleanWritten.contains(where: \.isNewline) || cleanWritten.count > 60 { return .needsSaid }
        if let now = Self.writtenNow(for: heard, words: words, texts: texts) {
            return now == cleanWritten ? .isThere : .changes(from: now)
        }
        return cleanSaid.isEmpty ? .listens : .ready
    }

    /// What the dictionary writes for a phrase now.
    static func writtenNow(for heard: String, words: [DictionaryReplacement], texts: [VoiceSnippet]) -> String? {
        let key = key(heard)
        if let text = texts.last(where: { Self.key($0.trigger) == key }) { return trimmed(text.expansion) }
        return words.last { Self.key($0.spoken) == key }?.written
    }

    /// The start of a text, for a sentence that names it.
    static func glimpse(_ text: String, upTo length: Int = 48) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= length ? line : line.prefix(length).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The stores take two phrases that differ only in case for one.
    static func key(_ phrase: String) -> String { trimmed(phrase).lowercased() }
}

// MARK: - The list

/// The words and the texts as one list, the newest first.
struct DictionaryList: Equatable {
    struct Row: Identifiable, Equatable {
        enum Content: Equatable {
            case word(DictionaryWordGroup)
            case text(VoiceSnippet)
        }

        let content: Content

        var id: String {
            switch content {
            case let .word(group): Self.id(ofWord: group.written)
            case let .text(snippet): Self.id(ofText: snippet.id)
            }
        }

        static func id(ofWord written: String) -> String { "word \(written)" }
        static func id(ofText id: UUID) -> String { "text \(id.uuidString)" }

        /// What is said for it, in the order it was taught. A word that has
        /// only a spelling is said as it is written.
        var said: [String] {
            switch content {
            case let .word(group):
                let variants = group.variants.map(\.spoken)
                return variants.isEmpty ? [group.written] : variants
            case let .text(snippet): return [snippet.trigger]
            }
        }

        var written: String {
            switch content {
            case let .word(group): group.written
            case let .text(snippet): snippet.expansion
            }
        }

        /// What can be taken away one by one: the ways a word is said, when
        /// there are several.
        var parts: [DictionaryReplacement] {
            guard case let .word(group) = content, group.entries.count > 1 else { return [] }
            return group.variants
        }

        /// It replaces exact matches and does not guide the speech model.
        var isTextOnly: Bool {
            guard case let .word(group) = content else { return false }
            return group.isTextOnly
        }

        func matches(_ wanted: String) -> Bool {
            (said + [written]).contains {
                $0.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    /// A list that is seen at a glance needs no search.
    static let searchedAbove = 20

    let rows: [Row]
    let total: Int

    var hasSearch: Bool { total > Self.searchedAbove }

    /// `fresh` are the rows added on this visit, the last one first: a word
    /// that was already there stands at the top too when it was just changed.
    init(words: [DictionaryReplacement] = [], texts: [VoiceSnippet] = [], fresh: [String] = [], query: String = "") {
        // Both stores add at the end.
        var all = DictionaryWordGroup.group(words.reversed()).map { group in
            Row(content: .word(DictionaryWordGroup(written: group.written, entries: group.entries.reversed())))
        }
        all += texts.reversed().map { Row(content: .text($0)) }
        if !fresh.isEmpty {
            let added = fresh.compactMap { id in all.first { $0.id == id } }
            all = added + all.filter { !fresh.contains($0.id) }
        }
        total = all.count
        let wanted = DictionaryDraft.trimmed(query)
        // The field is not there for a short list, and so filters nothing.
        rows = wanted.isEmpty || all.count <= Self.searchedAbove ? all : all.filter { $0.matches(wanted) }
    }
}

// MARK: - Changed

extension DictionaryList.Row {
    /// What the two fields show while this row is changed. Several ways to say a word stand in
    /// one field, with commas between them.
    var draft: DictionaryDraft {
        switch content {
        case let .word(group):
            DictionaryDraft(said: group.variants.map(\.spoken).joined(separator: ", "), written: group.written)
        case let .text(snippet): DictionaryDraft(said: snippet.trigger, written: snippet.expansion)
        }
    }

    /// The entries that a changed draft stands for, one for each way it is said.
    func entries(of changed: DictionaryDraft) -> [DictionaryDraft] {
        guard case let .word(group) = content else { return [changed] }
        var said = group.variants.map(\.spoken)
        if changed.said != draft.said {
            said = changed.said.split(separator: ",").map { DictionaryDraft.trimmed(String($0)) }.filter { !$0.isEmpty }
        }
        // The word itself is listened for too, as long as it is a word and not a text.
        let hadItself = group.variants.count < group.entries.count
        if said.isEmpty || hadItself && DictionaryKind(said: said[0], written: changed.written) == .word { said.append("") }
        return said.map { DictionaryDraft(said: $0, written: changed.written) }
    }

    /// What the form says of a changed row. Every way it is said, and the word itself, may belong to another entry,
    /// which would go then.
    func advice(
        on changed: DictionaryDraft, words: [DictionaryReplacement], texts: [VoiceSnippet]
    ) -> DictionaryDraft.Advice {
        for entry in entries(of: changed) {
            let advice = entry.advice(words: words, texts: texts)
            if case .changes = advice { return advice }
        }
        return changed.advice(words: words, texts: texts)
    }

    /// Whether an entry of the word store is a part of this row.
    func has(_ entry: DictionaryReplacement) -> Bool {
        guard case let .word(group) = content else { return false }
        return group.entries.contains { $0.id == entry.id }
    }

    func has(_ entry: VoiceSnippet) -> Bool {
        guard case let .text(snippet) = content else { return false }
        return snippet.id == entry.id
    }
}

// MARK: - Taken away, and back

/// What was removed last and where it stood.
struct DictionaryRemoval: Equatable {
    struct Word: Equatable {
        let place: Int
        let entry: DictionaryReplacement
    }

    struct Text: Equatable {
        let place: Int
        let entry: VoiceSnippet
    }

    var words: [Word] = []
    var texts: [Text] = []

    init(words ids: Set<UUID>, of all: [DictionaryReplacement]) {
        words = all.enumerated().filter { ids.contains($0.element.id) }.map { Word(place: $0.offset, entry: $0.element) }
    }

    init(text id: UUID, of all: [VoiceSnippet]) {
        texts = all.enumerated().filter { $0.element.id == id }.map { Text(place: $0.offset, entry: $0.element) }
    }

    /// Everything of a row, or one way in which its word is said.
    init(_ row: DictionaryList.Row, only part: UUID? = nil, words all: [DictionaryReplacement], texts: [VoiceSnippet]) {
        switch row.content {
        case let .word(group):
            let ids = part.map { [$0] } ?? group.entries.map(\.id)
            self.init(words: Set(ids), of: all)
        case let .text(snippet):
            self.init(text: snippet.id, of: texts)
        }
    }

    /// Only removing part of the row in the fields ends that edit.
    func affects(_ row: DictionaryList.Row) -> Bool {
        words.contains { row.has($0.entry) } || texts.contains { row.has($0.entry) }
    }

    /// Each one at its old place. What was taught again meanwhile stays as it
    /// is now.
    func back(into now: [DictionaryReplacement]) -> [DictionaryReplacement] {
        var result = now
        var known = Set(now.map { DictionaryDraft.key($0.spoken) })
        for word in words where known.insert(DictionaryDraft.key(word.entry.spoken)).inserted {
            result.insert(word.entry, at: min(word.place, result.count))
        }
        return result
    }

    func back(into now: [VoiceSnippet]) -> [VoiceSnippet] {
        var result = now
        var known = Set(now.map { DictionaryDraft.key($0.trigger) })
        for text in texts where known.insert(DictionaryDraft.key(text.entry.trigger)).inserted {
            result.insert(text.entry, at: min(text.place, result.count))
        }
        return result
    }
}

// MARK: - The app's two stores

extension AppState {
    /// Puts what the form holds where it belongs. The id of its row, or nil
    /// when it was not saved: the app has said why.
    func addToDictionary(_ draft: DictionaryDraft) -> String? {
        let key = DictionaryDraft.key(draft.heard)
        switch draft.kind {
        case .word:
            addDictionaryWord(written: draft.written, heardAs: draft.said)
            guard replacements.contains(where: {
                DictionaryDraft.key($0.spoken) == key && $0.written == draft.cleanWritten
            }) else { return nil }
            // One phrase writes one thing. The old entry goes only now that the
            // new one is safe.
            let old = snippets.indices.filter { DictionaryDraft.key(snippets[$0].trigger) == key }
            if !old.isEmpty { removeSnippets(at: IndexSet(old)) }
            return DictionaryList.Row.id(ofWord: draft.cleanWritten)
        case .text:
            addSnippet(trigger: draft.said, expansion: draft.cleanWritten)
            guard let text = snippets.last(where: {
                DictionaryDraft.key($0.trigger) == key && $0.expansion == draft.cleanWritten
            }) else { return nil }
            removeReplacements(ids: Set(replacements.filter { DictionaryDraft.key($0.spoken) == key }.map(\.id)))
            return DictionaryList.Row.id(ofText: text.id)
        }
    }

    /// An import can replace the words behind the same ids while the form is open.
    private func stillInDictionary(_ row: DictionaryList.Row) -> Bool {
        let current = switch row.content {
        case let .word(group): replacements.filter { $0.written == group.written } == group.entries
        case let .text(snippet): snippets.contains(snippet)
        }
        if !current {
            notify(DictationNotice(kind: .warning, topic: .dictionary, message: L10n.tr("Couldn’t save the change.")))
        }
        return current
    }

    /// Puts a changed draft in the place of a row. The id of the row it is now, or nil when it was
    /// not saved: the app has said why.
    func changeInDictionary(_ row: DictionaryList.Row, to draft: DictionaryDraft) -> String? {
        guard stillInDictionary(row) else { return nil }
        let entries = row.entries(of: draft)
        if case let .word(group) = row.content, entries.allSatisfy({ $0.kind == .word }) {
            return changeWord(group, to: entries)
        }
        var id: String?
        for entry in entries {
            id = addToDictionary(entry)
            if id == nil { return nil }
        }
        // The old entries go only now that the new ones are safe.
        let phrases = Set(entries.map { DictionaryDraft.key($0.heard) })
        removeReplacements(ids: Set(
            replacements.filter { row.has($0) && !phrases.contains(DictionaryDraft.key($0.spoken)) }.map(\.id)
        ))
        let old = snippets.indices.filter { row.has(snippets[$0]) && !phrases.contains(DictionaryDraft.key(snippets[$0].trigger)) }
        if !old.isEmpty { removeSnippets(at: IndexSet(old)) }
        return id
    }

    /// In one step, at its old place. What an entry knows besides its two words stays.
    private func changeWord(_ group: DictionaryWordGroup, to entries: [DictionaryDraft]) -> String? {
        var phrases: Set<String> = []
        var changed: [DictionaryReplacement] = []
        for entry in entries where phrases.insert(DictionaryDraft.key(entry.heard)).inserted {
            let key = DictionaryDraft.key(entry.heard)
            var one = group.entries.first { DictionaryDraft.key($0.spoken) == key }
                ?? DictionaryReplacement(spoken: entry.heard, written: entry.cleanWritten)
            one.spoken = entry.heard
            one.written = entry.cleanWritten
            changed.append(one)
        }
        let own = Set(group.entries.map(\.id))
        let place = replacements.firstIndex { own.contains($0.id) } ?? replacements.count
        // One phrase writes one thing.
        var all = replacements.filter { !own.contains($0.id) && !phrases.contains(DictionaryDraft.key($0.spoken)) }
        all.insert(contentsOf: changed, at: min(place, all.count))
        updateReplacements(all)
        guard replacements == all, let written = changed.first?.written else { return nil }
        let old = snippets.indices.filter { phrases.contains(DictionaryDraft.key(snippets[$0].trigger)) }
        if !old.isEmpty { removeSnippets(at: IndexSet(old)) }
        return DictionaryList.Row.id(ofWord: written)
    }

    func removeFromDictionary(_ row: DictionaryList.Row, only part: UUID?) -> DictionaryRemoval? {
        guard stillInDictionary(row) else { return nil }
        let taken = DictionaryRemoval(row, only: part, words: replacements, texts: snippets)
        return removeFromDictionary(taken) ? taken : nil
    }

    /// Whether it is gone now.
    func removeFromDictionary(_ removal: DictionaryRemoval) -> Bool {
        if !removal.words.isEmpty {
            let ids = Set(removal.words.map(\.entry.id))
            removeReplacements(ids: ids)
            return !replacements.contains { ids.contains($0.id) }
        }
        let ids = Set(removal.texts.map(\.entry.id))
        removeSnippets(at: IndexSet(snippets.indices.filter { ids.contains(snippets[$0].id) }))
        return !snippets.contains { ids.contains($0.id) }
    }

    /// The way back after a removal, exactly as it was. Whether it worked: if
    /// not, the app has said why.
    func putBack(_ removal: DictionaryRemoval) -> Bool {
        if !removal.words.isEmpty {
            let words = removal.back(into: replacements)
            updateReplacements(words)
            return replacements == words
        }
        let texts = removal.back(into: snippets)
        updateSnippets(texts)
        return snippets == texts
    }
}
