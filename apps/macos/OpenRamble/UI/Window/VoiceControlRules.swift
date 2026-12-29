import DictationCore
import Foundation

/// The local command sheet has no route to a recording, a file, or another app.
/// Even an exact speaker command is only a proposal until a person confirms it.
enum VoiceCommand: Equatable {
    case home, dictionary, settings(SettingsGroup), setting(Setting), hear(HearsChoice)

    var request: WindowRequest? {
        switch self {
        case .home: .page(.home)
        case .dictionary: .page(.dictionary)
        case .settings(let group):
            // A group alone is ignored while Settings is filtered. A row
            // clears the filter and scrolls the existing page to the section.
            SettingsPlan.rows(of: group).first.map(WindowRequest.setting) ?? .settings(group)
        case .setting(let row): .setting(row)
        case .hear: nil
        }
    }

    static func parse(
        _ text: String,
        showsReadsMyLips: Bool = true,
        showsLearnMyLips: Bool = true,
        showsForgetLips: Bool = false
    ) -> [VoiceCommand] {
        guard text.count <= 160 else { return [] }
        let cleaned = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        let words = cleaned.split { !$0.isLetter && !$0.isNumber }
        guard let first = words.first, words.count <= 12 else { return [] }
        // The local bilingual reader can hear the name as “Rumble”. This
        // prefix is optional inside the sheet and never starts a command.
        let addressed = ["ramble", "rumble", "рэмбл", "рамбл"].contains(String(first))
        let request = words.dropFirst(addressed ? 1 : 0)
        // “Switch to Everyone” quotes the whole command. Switch to “Everyone”
        // names a choice. Only the latter should offer the confirmation.
        guard let verb = request.first,
              !cleaned[..<verb.startIndex].unicodeScalars.contains(where: {
                  $0.properties.isQuotationMark || $0 == "\u{0060}"
              }) else { return [] }
        let phrase = request.joined(separator: " ")
        // Never infer a change from a search hit, a partial phrase or a longer sentence.
        switch phrase {
        case "switch to everyone", "switch to everyone here", "listen to everyone",
             "слушай всех", "переключись на всех", "переключись на все рядом":
            return [.hear(.everyone)]
        case "switch to only me", "listen only to me", "only listen to me",
             "слушай только меня", "переключись на только я":
            return [.hear(.onlyMe)]
        case "delete all", "delete everything", "удали все": return [.setting(.everything)]
        case "start recording", "record", "начни запись", "запиши": return [.setting(.recordKeys)]
        case "turn on the microphone", "turn on the camera", "дай доступ к микрофону", "включи камеру":
            return [.setting(.permissions)]
        case "teach my voice", "learn my voice", "запомни мой голос": return [.setting(.voice)]
        case "download a model", "download the model", "скачай модель": return [.setting(.speechModel)]
        default: break
        }
        let openings = ["show me ", "show ", "open ", "find ", "go to ", "покажи мне ", "покажи ", "открой ", "найди "]
        let opening = openings.first { phrase.hasPrefix($0) }
        let query = String(phrase.dropFirst(opening?.count ?? 0))
        switch query {
        case "", "ramble": return []
        case "home", "главная", "главную", "домой": return [.home]
        case "dictionary", "словарь": return [.dictionary]
        case "settings", "dictation", "настройки", "диктовка", "диктовку": return [.settings(.dictation)]
        case "privacy", "приватность", "конфиденциальность": return [.settings(.privacy)]
        case "recordings", "записи": return [.settings(.recordings)]
        case "shortcuts", "сочетания клавиш", "горячие клавиши": return [.settings(.shortcuts)]
        case "general", "advanced", "основные", "дополнительно": return [.settings(.ramble)]
        case "voice lock", "voice log", "войс лок", "войслок", "блокировка голоса", "блокировку голоса":
            return [.setting(.whoIsHeard)]
        case "microphone", "the microphone", "микрофон": return [.setting(.microphone)]
        case "camera", "the camera", "камера", "камеру":
            return [.setting(showsReadsMyLips ? .readsMyLips : .permissions)]
        case "permissions", "разрешения", "доступы": return [.setting(.permissions)]
        default: break
        }
        guard opening != nil else { return [] }
        // Follow the language that was spoken, even on a Mac set to the other one.
        let usesRussian = query.unicodeScalars.contains { (0x430...0x44f).contains($0.value) }
        let rows = Setting.matching(
            query,
            showsReadsMyLips: showsReadsMyLips,
            showsLearnMyLips: showsLearnMyLips,
            showsForgetLips: showsForgetLips,
            language: usesRussian ? .russian : .english
        )
        return rows.prefix(3).map { .setting($0) }
    }
}
