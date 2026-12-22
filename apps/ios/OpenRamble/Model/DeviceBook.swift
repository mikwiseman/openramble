import DictationCore
import RambleDevices

/// The dictionary and the numbers of this iPhone, as the person's other devices
/// share them.
@MainActor
final class DeviceBook: SharedBook {
    private let words: WordBook
    private let dictation: Dictation

    init(words: WordBook, dictation: Dictation) {
        self.words = words
        self.dictation = dictation
    }

    var sharedWords: [DictionaryReplacement]? { words.isUnread ? nil : words.entries }
    var sharedSnippets: [VoiceSnippet]? { words.isUnread ? nil : words.snippets }
    var sharedNumbers: RambleStatsSnapshot { dictation.statsSnapshot }

    func write(words entries: [DictionaryReplacement], snippets: [VoiceSnippet]?) throws {
        try words.replace(entries, snippets: snippets ?? words.snippets)
    }
}
