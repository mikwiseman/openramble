import Foundation

/// Stable identifier for every setting row in the Settings page.
/// Mirrors `Setting` in the macOS app so the pure search engine and
/// per-language keyword tables live in `DictationCore` and can be tested
/// directly on every platform.
public enum SettingsSearchKey: String, CaseIterable, Hashable, Sendable {
    case key, microphone, whoIsHeard, voice, readsMyLips, learnMyLips, liveWords, wordsPlace, windowSize, handsFreeEnd
    case quieterSound, pauseMusic, spaceAfter, soundWhenNotLanded, sendIt, whisperNote
    case callOffer, knownVoices, videoQuality
    case recordKeys, screenKeys, momentKeys, pasteKeys, editKeys, clicker
    case keep, cover, spotlight, everything, permissions, devices
    case appearance, language, presence, login, aiApps, commandLine, speechModel, hebrew
    case updates, tryEarly, version, problemLog, report, howItWorks, credits
}

/// Pure, stateless finder for Settings rows.
///
/// Matches against a setting's title, menu choices, former names, hints, and
/// everyday words in any word order, ignoring case and diacritics (including
/// Russian `ё`/`е`), tolerating one wrong letter in words of five or more
/// letters (plus adjacent letter swaps in four-letter words such as `onyl`),
/// and ranking the best fit first within each group.
public enum SettingsFinder: Sendable {
    /// One searchable setting assembled from its visible copy and menu choices.
    public struct Entry<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let title: String
        public let choices: [String]
        public let oldNames: [String]
        public let hints: [String]
        public let keywords: [String]

        public init(
            id: ID,
            title: String,
            choices: [String] = [],
            oldNames: [String] = [],
            hints: [String] = [],
            keywords: [String] = []
        ) {
            self.id = id
            self.title = title
            self.choices = choices
            self.oldNames = oldNames
            self.hints = hints
            self.keywords = keywords
        }
    }

    /// Matching settings belonging to one group, best fit first.
    public struct GroupMatches<Group: Hashable & Sendable, ID: Hashable & Sendable>: Equatable, Sendable {
        public let group: Group
        public let matches: [ID]

        public init(group: Group, matches: [ID]) {
            self.group = group
            self.matches = matches
        }
    }

    /// What the Settings page shows for a query.
    public enum PageResult<Group: Hashable & Sendable, ID: Hashable & Sendable>: Equatable, Sendable {
        /// Empty or whitespace-only query: show the whole page as usual.
        case wholePage
        /// Non-empty query with one or more matching groups.
        case matches([GroupMatches<Group, ID>])
        /// Non-empty query that matched no visible setting.
        case nothingFound
    }

    private enum FieldWeight: Int {
        case title = 500
        case choice = 400
        case oldName = 320
        case hint = 220
        case keyword = 180

        /// Exact whole-field match tier score for primary fields so exact hits
        /// rank cleanly and shared former names preserve page order.
        var exactTierScore: Int? {
            switch self {
            case .title: 10_000
            case .choice: 8_000
            case .oldName: 7_000
            case .hint, .keyword: nil
            }
        }

        var wholeMatchBonus: Int {
            switch self {
            case .title: 2000
            case .choice: 1600
            case .oldName: 1400
            case .hint: 900
            case .keyword: 1100
            }
        }

        var prefixBonus: Int {
            switch self {
            case .title: 600
            case .choice: 450
            case .oldName: 350
            case .hint: 180
            case .keyword: 220
            }
        }
    }

    private enum TokenQuality: Int, Comparable {
        case typo = 15
        case contains = 30
        case prefix = 60
        case exact = 100

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private struct PreparedField {
        let weight: FieldWeight
        let normalized: String
        let tokens: [String]

        func has(_ phrase: String) -> Bool { (" " + normalized).contains(" " + phrase) }
    }

    private static let keySymbols: Set<Character> = ["⌘", "⌥", "⌃", "⇧", "🌐"]

    /// Whether a query has no searchable tokens.
    public static func isQueryEmpty(_ query: String) -> Bool {
        tokens(of: query).isEmpty
    }

    /// Folds case, diacritics, directional marks, and script equivalents (`ё`→`е`,
    /// `ł`→`l`, `ø`→`o`, `đ`→`d`, `ħ`→`h`, `ß`→`ss`) consistently across platforms.
    public static func normalize(_ text: String) -> String {
        let folded = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .decomposedStringWithCanonicalMapping
        var result = String.UnicodeScalarView()
        result.reserveCapacity(folded.unicodeScalars.count)
        for scalar in folded.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            if scalar.value == 0x200E || scalar.value == 0x200F { continue }
            switch scalar {
            case "ё", "Ё": result.append("е")
            case "ł": result.append("l")
            case "ø": result.append("o")
            case "đ", "ð": result.append("d")
            case "ħ": result.append("h")
            case "ß":
                result.append("s")
                result.append("s")
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Splits normalized text into word/number tokens and standalone modifier symbols.
    public static func tokens(of text: String) -> [String] {
        let folded = normalize(text)
        var words: [String] = []
        var current = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else {
                if !current.isEmpty {
                    words.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                if keySymbols.contains(ch) {
                    words.append(String(ch))
                }
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Scores how well `entry` fits `query`, or `nil` if any query word does not fit.
    public static func score<ID: Hashable & Sendable>(_ query: String, entry: Entry<ID>) -> Int? {
        let queryTokens = tokens(of: query)
        guard !queryTokens.isEmpty else { return nil }
        let normalizedQuery = queryTokens.joined(separator: " ")
        return score(queryTokens: queryTokens, normalizedQuery: normalizedQuery, entry: entry)
    }

    /// Matching settings in best-fit order; ties preserve the original order in `entries`.
    public static func matching<ID: Hashable & Sendable>(_ query: String, in entries: [Entry<ID>]) -> [ID] {
        let queryTokens = tokens(of: query)
        guard !queryTokens.isEmpty else { return [] }
        let phrase = phrase(queryTokens, isIn: entries)
        return bestFirst(entries, queryTokens: queryTokens, phrase: phrase)
    }

    /// Groups matching settings under their group headings, preserving group order
    /// and placing the best fit first within each group.
    public static func grouped<Group: Hashable & Sendable, ID: Hashable & Sendable>(
        _ query: String,
        groups: [(group: Group, entries: [Entry<ID>])]
    ) -> PageResult<Group, ID> {
        let queryTokens = tokens(of: query)
        guard !queryTokens.isEmpty else { return .wholePage }
        let phrase = phrase(queryTokens, isIn: groups.flatMap(\.entries))
        let result = groups.compactMap { item -> GroupMatches<Group, ID>? in
            let matches = bestFirst(item.entries, queryTokens: queryTokens, phrase: phrase)
            return matches.isEmpty ? nil : GroupMatches(group: item.group, matches: matches)
        }
        return result.isEmpty ? .nothingFound : .matches(result)
    }

    // MARK: - Scoring internals

    private static func bestFirst<ID: Hashable & Sendable>(
        _ entries: [Entry<ID>], queryTokens: [String], phrase: String?
    ) -> [ID] {
        let normalizedQuery = queryTokens.joined(separator: " ")
        return entries.enumerated()
            .compactMap { index, entry -> (index: Int, score: Int, id: ID)? in
                if let phrase, !prepare(entry).contains(where: { $0.has(phrase) }) { return nil }
                return score(queryTokens: queryTokens, normalizedQuery: normalizedQuery, entry: entry)
                    .map { (index, $0, entry.id) }
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.id)
    }

    /// Several words that stand together somewhere are meant together: "only me"
    /// is not looked for in "Only on this Mac" and "while I talk to me". The last
    /// word may still be being typed.
    private static func phrase<ID: Hashable & Sendable>(_ queryTokens: [String], isIn entries: [Entry<ID>]) -> String? {
        guard queryTokens.count > 1 else { return nil }
        let phrase = queryTokens.joined(separator: " ")
        return entries.contains { prepare($0).contains { $0.has(phrase) } } ? phrase : nil
    }

    private static func score<ID: Hashable & Sendable>(
        queryTokens: [String],
        normalizedQuery: String,
        entry: Entry<ID>
    ) -> Int? {
        let fields = prepare(entry)
        guard !fields.isEmpty else { return nil }

        if let exactTier = fields.compactMap({ $0.normalized == normalizedQuery ? $0.weight.exactTierScore : nil }).max() {
            return exactTier
        }

        var total = 0
        for queryToken in queryTokens {
            var bestForToken: Int?
            for field in fields {
                for candidate in field.tokens {
                    guard let quality = matchQuality(query: queryToken, candidate: candidate) else { continue }
                    let candidateScore = field.weight.rawValue + quality.rawValue
                    if bestForToken.map({ candidateScore > $0 }) ?? true {
                        bestForToken = candidateScore
                    }
                }
            }
            guard let best = bestForToken else { return nil }
            total += best
        }

        // Phrase and single-field bonuses so exact title/choice hits rank ahead of
        // scattered word matches.
        var bestPhraseBonus = 0
        for field in fields {
            if field.normalized == normalizedQuery {
                bestPhraseBonus = max(bestPhraseBonus, field.weight.wholeMatchBonus)
            } else if field.normalized.hasPrefix(normalizedQuery) {
                bestPhraseBonus = max(bestPhraseBonus, field.weight.prefixBonus)
            }
            if queryTokens.count > 1, allTokensMatch(queryTokens, in: field.tokens) {
                bestPhraseBonus = max(bestPhraseBonus, 300 + field.weight.rawValue / 2)
            }
        }
        return total + bestPhraseBonus
    }

    private static func prepare<ID: Hashable & Sendable>(_ entry: Entry<ID>) -> [PreparedField] {
        var fields: [PreparedField] = []
        func append(_ text: String, weight: FieldWeight) {
            let toks = tokens(of: text)
            guard !toks.isEmpty else { return }
            fields.append(PreparedField(weight: weight, normalized: toks.joined(separator: " "), tokens: toks))
        }
        append(entry.title, weight: .title)
        for text in entry.choices { append(text, weight: .choice) }
        for text in entry.oldNames { append(text, weight: .oldName) }
        for text in entry.hints { append(text, weight: .hint) }
        for text in entry.keywords { append(text, weight: .keyword) }
        return fields
    }

    private static func allTokensMatch(_ queryTokens: [String], in fieldTokens: [String]) -> Bool {
        queryTokens.allSatisfy { query in
            fieldTokens.contains { matchQuality(query: query, candidate: $0) != nil }
        }
    }

    private static func matchQuality(query: String, candidate: String) -> TokenQuality? {
        if query == candidate { return .exact }
        if candidate.hasPrefix(query) { return .prefix }
        if query.count >= 3, candidate.contains(query) { return .contains }
        if isTypoMatch(query: query, candidate: candidate) { return .typo }
        return nil
    }

    /// Tolerates one substitution, insertion, deletion, or adjacent swap for
    /// words of five or more letters, and a single adjacent swap for four-letter
    /// words (so `onyl` finds `only` without false positives like `dark`/`mark`).
    private static func isTypoMatch(query: String, candidate: String) -> Bool {
        let q = Array(query)
        let c = Array(candidate)
        if q.count >= 5 {
            return isWithinOneEdit(q, c)
        }
        if q.count == 4, c.count == 4 {
            return isSingleAdjacentTransposition(q, c)
        }
        return false
    }

    private static func isSingleAdjacentTransposition(_ a: [Character], _ b: [Character]) -> Bool {
        guard a.count == b.count else { return false }
        var i = 0
        while i < a.count, a[i] == b[i] { i += 1 }
        guard i + 1 < a.count else { return false }
        guard a[i] == b[i + 1], a[i + 1] == b[i] else { return false }
        var j = i + 2
        while j < a.count {
            if a[j] != b[j] { return false }
            j += 1
        }
        return true
    }

    /// Optimal string alignment distance == 1 (substitution, insertion, deletion,
    /// or single adjacent transposition) in O(n) with no heap allocations.
    private static func isWithinOneEdit(_ a: [Character], _ b: [Character]) -> Bool {
        let m = a.count, n = b.count
        if m == n {
            var i = 0
            while i < m, a[i] == b[i] { i += 1 }
            guard i < m else { return false }
            // Adjacent transposition.
            if i + 1 < m, a[i] == b[i + 1], a[i + 1] == b[i] {
                var j = i + 2
                while j < m {
                    if a[j] != b[j] { return false }
                    j += 1
                }
                return true
            }
            // Single substitution.
            var j = i + 1
            while j < m {
                if a[j] != b[j] { return false }
                j += 1
            }
            return true
        }
        if m + 1 == n {
            return isSingleDeletion(shorter: a, longer: b)
        }
        if m == n + 1 {
            return isSingleDeletion(shorter: b, longer: a)
        }
        return false
    }

    private static func isSingleDeletion(shorter: [Character], longer: [Character]) -> Bool {
        var i = 0
        while i < shorter.count, shorter[i] == longer[i] { i += 1 }
        while i < shorter.count {
            if shorter[i] != longer[i + 1] { return false }
            i += 1
        }
        return true
    }
}

/// Everyday words people type when looking for a setting, one table per language.
///
/// English and Russian carry curated 3–8 word synonyms per setting; every other
/// language draws strictly from existing translated strings in `Localizable.strings`
/// (with Mac-only `Glossary.strings` additions supplied by the Mac app).
public enum SettingsSearchWords: Sendable {
    public static func extraWords(for key: SettingsSearchKey, language: AppLanguage) -> [String] {
        switch language {
        case .english: english[key] ?? []
        case .russian: russian[key] ?? []
        default: localizedSharedWords(for: key, language: language)
        }
    }

    /// Curated everyday English words (3–8 per setting; `whoIsHeard` and `voice`
    /// include every phrase requested for Voice Lock and whispering).
    public static let english: [SettingsSearchKey: [String]] = [
        .key: ["hotkey", "shortcut", "trigger", "modifier", "push to talk", "globe", "dictate key", "hold"],
        .microphone: ["mic", "audio input", "headset", "airpods", "input device", "recording device"],
        .whoIsHeard: ["only me", "my voice", "voice lock", "other people", "strangers", "noise", "cafe", "whisper", "teach"],
        .voice: ["only me", "my voice", "voice lock", "other people", "strangers", "noise", "cafe", "whisper", "teach"],
        .readsMyLips: ["camera", "webcam", "video", "mouth", "lips", "visual"],
        .learnMyLips: ["lips", "mouth", "adapt", "personal", "training"],
        .liveWords: ["live preview", "captions", "subtitles", "overlay", "streaming", "real time"],
        .wordsPlace: ["position", "overlay", "placement", "location", "banner", "hud"],
        .windowSize: ["compact", "mini", "overlay", "capsule", "pill", "scale"],
        .handsFreeEnd: ["silence", "auto stop", "hands free", "pause", "timeout", "automatic"],
        .quieterSound: ["duck", "ducking", "volume", "lower", "mute", "speakers", "quiet"],
        .pauseMusic: ["media", "spotify", "apple music", "playback", "mute", "audio"],
        .spaceAfter: ["trailing space", "whitespace", "spacing", "blank", "gap"],
        .soundWhenNotLanded: ["alert", "beep", "chime", "notification", "feedback", "audio cue"],
        .sendIt: ["enter", "submit", "return key", "auto send", "chat", "messenger"],
        .whisperNote: ["whispered", "under my breath", "aside", "quiet voice", "tone", "prompt"],
        .callOffer: ["zoom", "meet", "teams", "meeting", "detect calls", "auto record"],
        .videoQuality: ["video", "screen recording", "file size", "compression", "resolution", "MP4"],
        .knownVoices: ["speakers", "voiceprints", "participants", "people", "diarization", "names", "known voices"],
        .recordKeys: ["meeting", "system audio", "shortcut", "hotkey", "capture", "call"],
        .screenKeys: ["screencast", "video", "display", "monitor", "capture", "shortcut"],
        .momentKeys: ["bookmark", "mark", "moment", "flag", "timestamp", "highlight", "pin", "shortcut"],
        .pasteKeys: ["clipboard", "recent", "repeat", "insert", "shortcut", "hotkey"],
        .editKeys: ["rewrite", "apple intelligence", "proofread", "modify", "selection", "shortcut"],
        .clicker: ["clicker", "presenter", "remote", "foot pedal", "side buttons", "hardware", "bluetooth"],
        .keep: ["retention", "auto delete", "expire", "storage", "days", "archive"],
        .cover: ["cover", "blur", "hide", "redact", "mask", "sensitive", "privacy", "screen share"],
        .spotlight: ["index", "macos search", "finder search", "lookup", "indexing"],
        .everything: ["everything", "backup", "markdown", "erase", "wipe", "clear history", "audio files", "finder"],
        .permissions: ["privacy", "system settings", "grant", "access", "screen recording", "repair"],
        .devices: ["iphone", "ipad", "sync", "local network", "wifi", "pair", "lan"],
        .appearance: ["theme", "dark mode", "light mode", "color scheme", "night", "style"],
        .language: ["locale", "interface", "translation", "ui language", "region"],
        .presence: ["icon", "tray", "status bar", "visibility", "hide dock"],
        .login: ["autostart", "boot", "startup", "launch automatically", "open at login"],
        .aiApps: ["mcp", "plugin", "claude", "codex", "antigravity", "agent", "assistant"],
        .commandLine: ["command line", "cli", "terminal", "shell", "openramble", "script", "bash", "zsh"],
        .speechModel: ["asr", "offline", "parakeet", "download", "recognition", "personal model", "cleaner"],
        .hebrew: ["ivrit", "rtl", "israel", "language model", "keyboard"],
        .updates: ["auto update", "sparkle", "upgrade", "new version", "release", "check"],
        .tryEarly: ["beta", "test version", "experiments", "experimental", "preview", "labs"],
        .version: ["build", "about", "release", "number", "check now", "info"],
        .problemLog: ["problem log", "debug", "diagnostics", "logs", "troubleshooting", "console", "trace"],
        .report: ["bug", "issue", "feedback", "support", "crash", "diagnostics", "zip"],
        .howItWorks: ["guide", "help", "manual", "documentation", "faq", "tutorial"],
        .credits: ["open source", "attribution", "mit", "github", "third party", "about", "font"],
    ]

    /// Curated everyday Russian words (5–8 per setting).
    public static let russian: [SettingsSearchKey: [String]] = [
        .key: ["горячая клавиша", "клавиша", "кнопка", "удерживать", "диктовка", "модификатор", "глобус"],
        .microphone: ["мик", "микрофон", "гарнитура", "наушники", "вход", "устройство ввода"],
        .whoIsHeard: ["только я", "мой голос", "чужие", "незнакомцы", "шум", "кафе", "шёпот", "обучить"],
        .voice: ["только я", "мой голос", "чужие", "незнакомцы", "шум", "кафе", "шёпот", "обучить"],
        .readsMyLips: ["камера", "вебкамера", "видео", "губы", "рот", "чтение по губам"],
        .learnMyLips: ["губы", "рот", "обучение", "персональный", "адаптация"],
        .liveWords: ["предпросмотр", "субтитры", "текст на экране", "наложение", "в реальном времени"],
        .wordsPlace: ["расположение", "позиция", "место", "окно", "сверху", "снизу"],
        .windowSize: ["размер", "компактный", "мини", "капсула", "масштаб", "панель"],
        .handsFreeEnd: ["тишина", "автостоп", "без удержания", "пауза", "остановка", "автоматически"],
        .quieterSound: ["тише", "громкость", "приглушить", "звук", "динамики", "приглушение"],
        .pauseMusic: ["медиа", "музыка", "плеер", "воспроизведение", "пауза", "аудио"],
        .spaceAfter: ["пробел", "отступ", "автопробел", "в конце", "разделитель"],
        .soundWhenNotLanded: ["сигнал", "оповещение", "звуковой сигнал", "уведомление", "писк"],
        .sendIt: ["отправь", "энтер", "ввод", "отправка", "чат", "мессенджер"],
        .whisperNote: ["шёпотом", "шептать", "вполголоса", "тихий голос", "интонация", "нейросеть"],
        .callOffer: ["звонок", "созвон", "встреча", "зум", "автозапись", "митинг"],
        .videoQuality: ["видео", "запись экрана", "размер файла", "сжатие", "разрешение", "MP4"],
        .knownVoices: ["спикеры", "собеседники", "люди", "участники", "имена", "отпечатки голоса"],
        .recordKeys: ["запись", "созвон", "системный звук", "сочетание", "горячая клавиша"],
        .screenKeys: ["экран", "видео", "скринкаст", "дисплей", "монитор", "сочетание"],
        .momentKeys: ["момент", "закладка", "флаг", "метка", "таймкод", "отметка", "сочетание"],
        .pasteKeys: ["буфер", "вставить", "последняя", "повторить", "сочетание"],
        .editKeys: ["редактировать", "переписать", "правка", "выделение", "сочетание"],
        .clicker: ["мышь", "пульт", "кликер", "боковые кнопки", "презентер", "блютуз"],
        .keep: ["хранение", "удаление", "срок", "архив", "история", "очистка"],
        .cover: ["скрыть", "размыть", "спрятать", "приватность", "демонстрация экрана", "маска"],
        .spotlight: ["индекс", "поиск macos", "спотлайт", "индексация", "найти"],
        .everything: ["экспорт", "удалить всё", "очистить", "файлы", "архив", "бэкап"],
        .permissions: ["разрешения", "доступ", "универсальный доступ", "системные настройки", "права", "починить"],
        .devices: ["айфон", "синхронизация", "локальная сеть", "вайфай", "подключить", "телефон"],
        .appearance: ["тема", "тёмная тема", "светлая тема", "оформление", "ночной режим", "цвет"],
        .language: ["интерфейс", "перевод", "локализация", "регион", "язык интерфейса"],
        .presence: ["иконка", "значок", "строка меню", "док", "трей", "панель"],
        .login: ["автозапуск", "автозагрузка", "при включении", "старт", "запуск"],
        .aiApps: ["плагин", "ии", "нейросеть", "агент", "подключить", "ассистент"],
        .commandLine: ["терминал", "консоль", "командная строка", "скрипт", "утилита"],
        .speechModel: ["модель", "распознавание", "офлайн", "загрузка", "дополнительные модели", "обучение"],
        .hebrew: ["иврит", "израиль", "клавиатура", "справа налево", "модель"],
        .updates: ["обновления", "автообновление", "новая версия", "проверка", "релиз"],
        .tryEarly: ["бета", "тестовая версия", "эксперименты", "экспериментальные", "предварительная версия"],
        .version: ["версия", "сборка", "о программе", "номер", "проверить сейчас"],
        .problemLog: ["логи", "журнал", "отладка", "диагностика", "ошибки"],
        .report: ["ошибка", "баг", "поддержка", "отчёт", "проблема", "папка поддержки"],
        .howItWorks: ["руководство", "справка", "помощь", "инструкция", "документация"],
        .credits: ["авторы", "лицензии", "открытый код", "библиотеки", "о программе", "шрифт"],
    ]

    /// Extra words for the other 24 languages, built strictly from existing
    /// translated strings in `DictationCore`'s `Localizable.strings`.
    private static func localizedSharedWords(for key: SettingsSearchKey, language: AppLanguage) -> [String] {
        switch key {
        case .key:
            [
                L10n.tr("Dictation key", language: language),
                L10n.tr("The key you hold down while dictating", language: language),
            ]
        case .microphone:
            [
                L10n.tr("Microphone access", language: language),
                L10n.tr("Which input to record through. The system default follows whatever your Mac is using.", language: language),
            ]
        case .whoIsHeard:
            [
                L10n.tr("Voice Lock", language: language),
                L10n.tr("Add my voice", language: language),
                L10n.tr("Separates your voice from others on this Mac.", language: language),
                L10n.tr("Add my whisper", language: language),
                L10n.tr("Whisper again", language: language),
                L10n.tr("When someone else speaks, leave their words where they are.", language: language),
            ]
        case .voice:
            [
                L10n.tr("Voice Lock", language: language),
                L10n.tr("Add my voice", language: language),
                L10n.tr("Separates your voice from others on this Mac.", language: language),
                L10n.tr("Add my whisper", language: language),
                L10n.tr("Whisper again", language: language),
                L10n.tr("Remove whisper", language: language),
                L10n.tr("Another language", language: language),
                L10n.tr("Remove other language", language: language),
                L10n.tr("What Ramble learns about your voice stays on this Mac. You can delete it in Settings.", language: language),
            ]
        case .readsMyLips:
            [
                L10n.tr("Camera", language: language),
                L10n.tr("Camera Settings", language: language),
                L10n.tr("lip reading", language: language),
                L10n.tr("Camera pictures stay in memory on this Mac and are never saved.", language: language),
            ]
        case .learnMyLips:
            [
                L10n.tr("lip reading", language: language),
                L10n.tr("Saves measurements of how your lips move, only on this Mac.", language: language),
            ]
        case .liveWords:
            [
                L10n.tr("Your transcript appears here as you speak.", language: language),
            ]
        case .wordsPlace:
            [
                L10n.tr("Position", language: language),
            ]
        case .windowSize:
            [
                L10n.tr("Listening", language: language),
            ]
        case .handsFreeEnd:
            [
                L10n.tr("Stop", language: language),
            ]
        case .quieterSound:
            [
                L10n.tr("Mac audio", language: language),
            ]
        case .pauseMusic:
            [
                L10n.tr("Pause", language: language),
            ]
        case .spaceAfter:
            [
                L10n.tr("Space", language: language),
            ]
        case .soundWhenNotLanded:
            [
                L10n.tr("Not pasted.", language: language),
            ]
        case .sendIt:
            [
                L10n.tr("“Send it”", language: language),
                L10n.tr("Spoken commands", language: language),
            ]
        case .whisperNote:
            [
                L10n.tr("Add my whisper", language: language),
            ]
        case .callOffer:
            [
                L10n.tr("Meeting", language: language),
                L10n.tr("Call in progress", language: language),
                L10n.tr("Record this call, only on this Mac", language: language),
            ]
        case .videoQuality:
            [L10n.tr("Screen recording", language: language), "MP4"]
        case .knownVoices:
            [
                L10n.tr("Name this speaker", language: language),
                L10n.tr("Remember this voice, only on this Mac", language: language),
            ]
        case .recordKeys:
            [
                L10n.tr("System Audio", language: language),
                L10n.tr("Mac audio", language: language),
                L10n.tr("Meeting", language: language),
                L10n.tr("Shortcuts", language: language),
            ]
        case .screenKeys:
            [
                L10n.tr("Screen recording", language: language),
                L10n.tr("Display", language: language),
                L10n.tr("Screen recording video", language: language),
                L10n.tr("Shortcuts", language: language),
            ]
        case .momentKeys:
            [
                L10n.tr("Shortcuts", language: language),
            ]
        case .pasteKeys:
            [
                L10n.tr("Paste", language: language),
                L10n.tr("Paste last dictation", language: language),
                L10n.tr("Copy last dictation", language: language),
                L10n.tr("Shortcuts", language: language),
            ]
        case .editKeys:
            [
                L10n.tr("Editing selection on this Mac", language: language),
                L10n.tr("Finish setup before editing selected text by voice.", language: language),
                L10n.tr("On-device Apple Intelligence is not available on this Mac.", language: language),
                L10n.tr("Shortcuts", language: language),
            ]
        case .clicker:
            [
                L10n.tr("Mouse side buttons", language: language),
                L10n.tr("Presentation remote", language: language),
                L10n.tr("Hold Back or Forward to dictate. While this is on, they no longer go back and forward.", language: language),
            ]
        case .keep:
            [
                L10n.tr("History", language: language),
                L10n.tr("Delete all dictations?", language: language),
            ]
        case .cover:
            [
                L10n.tr("Hide", language: language),
                L10n.tr("Hidden dictation", language: language),
                L10n.tr("Show text", language: language),
            ]
        case .spotlight:
            [
                L10n.tr("Privacy", language: language),
            ]
        case .everything:
            [
                L10n.tr("History", language: language),
                L10n.tr("Show in Finder", language: language),
                L10n.tr("Export…", language: language),
                L10n.tr("Delete all…", language: language),
                L10n.tr("The dictations and their audio are removed from this Mac.", language: language),
            ]
        case .permissions:
            [
                L10n.tr("Accessibility", language: language),
                L10n.tr("Accessibility access", language: language),
                L10n.tr("Microphone access", language: language),
                L10n.tr("Open Accessibility settings", language: language),
                L10n.tr("Screen Recording Settings", language: language),
            ]
        case .devices:
            [
                L10n.tr("Your devices", language: language),
                L10n.tr("Add a device", language: language),
                L10n.tr("Allow Ramble to use your local network in Settings.", language: language),
                L10n.tr("Your dictionary and your word count stay the same on all of them, over your own network, without the internet.", language: language),
            ]
        case .appearance:
            [
                L10n.tr("General", language: language),
            ]
        case .language:
            [
                L10n.tr("Interface language", language: language),
            ]
        case .presence:
            [
                L10n.tr("Menu bar", language: language),
                L10n.tr("Dock", language: language),
                L10n.tr("Menu bar and Dock", language: language),
            ]
        case .login:
            [
                L10n.tr("General", language: language),
            ]
        case .aiApps:
            [
                L10n.tr("Integrations", language: language),
                L10n.tr("Connect", language: language),
                L10n.tr("Connected", language: language),
                L10n.tr("Reconnect", language: language),
                L10n.tr("Copy for an AI app", language: language),
                L10n.tr("Connecting adds a plugin on this Mac. Your AI app can then search your dictations and recordings, learn your names, and publish the recordings you choose. Ramble itself still sends nothing.", language: language),
            ]
        case .commandLine:
            [
                L10n.tr("Integrations", language: language),
                L10n.tr("Install", language: language),
                L10n.tr("Reinstall", language: language),
                L10n.tr("The command and the plugin’s MCP server (openramble-mcp) run only on this Mac and open no network ports.", language: language),
            ]
        case .speechModel:
            [
                L10n.tr("Extra downloads", language: language),
                L10n.tr("sound cleaner", language: language),
                L10n.tr("Ready for offline dictation.", language: language),
                L10n.tr("Update speech model", language: language),
                L10n.tr("Delete speech model…", language: language),
            ]
        case .hebrew:
            [
                L10n.tr("Hebrew is ready", language: language),
                L10n.tr("Keyboard settings…", language: language),
                L10n.tr("Remove Hebrew?", language: language),
            ]
        case .updates:
            [
                L10n.tr("Check now", language: language),
                L10n.tr("Checks once a day. This sends the app version and your IP address, nothing else. If you turn it off, Ramble goes online only when you ask.", language: language),
            ]
        case .tryEarly:
            // The same word in all of them.
            ["beta"]
        case .version:
            [
                L10n.tr("Check now", language: language),
                L10n.tr("Copy version", language: language),
            ]
        case .problemLog:
            [
                L10n.tr("Show support folder", language: language),
            ]
        case .report:
            [
                L10n.tr("Show support folder", language: language),
                L10n.tr("Saving report", language: language),
            ]
        case .howItWorks:
            [
                L10n.tr("How Ramble works", language: language),
            ]
        case .credits:
            [
                L10n.tr("Licenses", language: language),
                L10n.tr("Speech recognition runs on Ramble’s own local engine (Metal on Apple silicon, CPU on Intel). Sparkle is licensed under MIT.", language: language),
            ]
        }
    }
}
