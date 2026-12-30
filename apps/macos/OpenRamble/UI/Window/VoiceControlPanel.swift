import DictationCore
import SwiftUI

struct VoiceControlPanel: View {
    enum Action {
        case close, listen, finish, choose(VoiceCommand), undo, setup(Setting)
    }

    let phase: VoiceControlSession.Phase
    let access: VoiceControlSheet.Access
    var language: AppLanguage = L10n.shared.language
    let respond: (Action) -> Void
    private var ru: Bool { language == .russian }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Text(ru ? "Голосовое управление" : "Voice controls").bauspiel(WindowType.smallStrong)
                if phase == .listening {
                    Circle()
                        .fill(Bauspiel.Palette.live)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Spacer()
                Text("⇧⌘K").bauspiel(WindowType.small).foregroundStyle(Bauspiel.Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                switch access {
                case .ready: contents
                case .busy:
                    message(ru ? "Сейчас Ramble занят" : "Ramble is busy",
                            ru ? "Дождитесь конца записи или настройки, затем попробуйте ещё раз."
                                : "Finish the current recording or setup, then try again.")
                case .needs(let setting):
                    message(ru ? "Сначала нужна настройка" : "One more step",
                            ru ? "Проверьте этот пункт в настройках Ramble."
                                : "Check this setting in Ramble before you speak.")
                    route(setting.title(language: language), to: .setup(setting))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(ru ? "Закрыть" : "Close") { respond(.close) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.pill(isCloseAlone ? .soft : .quiet))
                if access == .ready { actions }
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .calmSheet(width: 496)
    }

    /// There is nothing else to press.
    private var isCloseAlone: Bool { access != .ready || phase == .recognizing }

    @ViewBuilder private var contents: some View {
        switch phase {
        case .ready, .missed, .stale:
            message(startTitle, ru ? "Например, «Открой настройки» или «Слушай только меня»."
                                   : "Try “Open settings” or “Listen only to me”.")
            Text(ru ? "До 6 секунд. На этом Mac, без сохранения звука и текста."
                    : "Up to 6 seconds on this Mac. No audio or text is saved.")
                .bauspiel(WindowType.small)
                .foregroundStyle(Bauspiel.Palette.secondary)
        case .listening:
            message(ru ? "Слушаю…" : "Listening…",
                    ru ? "Скажите одну команду. Остановлюсь после паузы или через 6 секунд."
                        : "Say one command. Listening stops after a pause or 6 seconds.")
        case .recognizing:
            message(ru ? "Проверяю команду…" : "Checking the command…",
                    ru ? "Микрофон выключен." : "The microphone is off.")
        case let .choices(commands, _):
            if case .hear(let choice) = commands.first {
                let title = choice.title(language: language)
                message(ru ? "Выбрать «\(title)»?" : "Switch to “\(title)”?", effect(of: choice))
            } else {
                Text(ru ? "Что открыть в Ramble?" : "What should Ramble open?")
                    .bauspiel(WindowType.title)
                VStack(spacing: 0) {
                    ForEach(commands.indices, id: \.self) { index in
                        let command = commands[index]
                        if index > 0 { Hairline() }
                        route(name(command), to: .choose(command))
                    }
                }
            }
        case .changed(let choice):
            let title = choice.title(language: language)
            message(ru ? "Теперь «\(title)»" : "Switched to “\(title)”", effect(of: choice))
        case .already(let choice):
            let title = choice.title(language: language)
            message(ru ? "Уже выбрано «\(title)»" : "Already set to “\(title)”", effect(of: choice))
        }
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .listening:
            Button(L10n.tr("Done", language: language)) { respond(.finish) }
                .buttonStyle(.pill(.ink)).keyboardShortcut(.defaultAction)
        case .recognizing: EmptyView()
        case .changed:
            Button(L10n.mac("Undo", language: language)) { respond(.undo) }.buttonStyle(.pill(.ink))
        case .choices(let choices, _):
            Button(L10n.tr("Try again", language: language)) { respond(.listen) }.buttonStyle(.pill(.quiet))
            if case .hear(let choice) = choices.first {
                // No default action here. A second Return must not confirm a change.
                Button(choice.title(language: language)) { respond(.choose(.hear(choice))) }
                    .buttonStyle(.pill(.ink))
            }
        default:
            Button(ru ? "Сказать команду" : "Speak a command") { respond(.listen) }
                .buttonStyle(.pill(.ink)).keyboardShortcut(.defaultAction)
        }
    }

    private var startTitle: String {
        switch phase {
        case .missed: ru ? "Не разобрал команду" : "I missed that command"
        case .stale: ru ? "Настройка уже изменилась" : "That setting has changed"
        default: ru ? "Что сделать?" : "What should Ramble do?"
        }
    }

    private func effect(of choice: HearsChoice) -> String {
        switch choice {
        case .onlyMe: ru ? "Ramble постарается не включать в диктовку чужие слова."
                         : "Ramble will try to keep nearby voices out of your dictation."
        case .everyone: ru ? "В диктовку могут попасть слова других людей рядом."
                           : "Nearby voices may appear in your dictation."
        }
    }

    private func name(_ command: VoiceCommand) -> String {
        switch command {
        case .home: L10n.mac("Home", language: language)
        case .dictionary: L10n.tr("Dictionary", language: language)
        case .settings(let group): group.title
        case .setting(let setting): setting.title(language: language)
        case .hear(let choice): choice.title(language: language)
        }
    }

    @ViewBuilder private func message(_ title: String, _ detail: String) -> some View {
        Text(title).bauspiel(WindowType.title)
        Text(detail).bauspiel(WindowType.text).foregroundStyle(Bauspiel.Palette.ink2)
    }

    private func route(_ title: String, to action: Action) -> some View {
        Button { respond(action) } label: {
            HStack {
                Text(title).bauspiel(WindowType.textStrong).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Bauspiel.Palette.caption)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
