import AppKit
import DictationAudio
import DictationCore
import LocalASR
import SwiftUI

/// Home and Help take the same routes. Nothing begins recording or downloads on "Try it".
extension ReleaseTry {
    var situation: Situation {
        switch self {
        case .screen: .screen
        case .lips, .whisper: .quiet
        case .onlyMe: .people
        }
    }

    var benefit: String {
        switch self {
        case .screen: ScreenWords.invitation
        case .lips: L10n.mac("Uses the camera to understand your whisper in English.")
        case .whisper: L10n.mac("Whisper, and Ramble writes it.")
        case .onlyMe: L10n.mac("Hear how Ramble keeps your voice and filters out a stranger talking beside you.")
        }
    }
}

struct WhatsNewCard: View {
    var state: AppState
    let window: WindowModel
    let feature: ReleaseTry
    @Environment(\.controlActiveState) private var activity

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: feature == .lips ? "camera" : feature.situation.symbol)
                .font(.system(size: 23))
                .accessibilityHidden(true)
            Text(feature.benefit)
                .written(WindowType.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.mac("Try it")) {
                state.dismissWhatsNewCard()
                window.carryOut(state.route(to: feature))
            }
            .buttonStyle(.pill(.ink))
            .fixedSize()
            .accessibilityHint(feature.benefit)
            Button(action: state.dismissWhatsNewCard) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.pill(.quiet, height: 28, round: true))
            .accessibilityLabel(L10n.tr("Dismiss"))
            .help(L10n.tr("Dismiss"))
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 14))
        .modifier(Pane())
        .accessibilityElement(children: .contain)
        .onChange(of: activity, initial: true) { _, now in
            if now == .key, state.releaseToShow == feature { state.showedRelease(feature) }
        }
    }
}

/// One line per situation. The quiet row has the camera as a second way to whisper.
enum Situation: CaseIterable, Hashable, Sendable {
    case people, quiet, screen, meeting, languages, name, file, commands

    static var heading: String { L10n.mac("What Ramble can do") }

    static func rows(voices: Bool, systemAudio: Bool, controls: Bool) -> [Self] {
        allCases.filter {
            switch $0 {
            case .people: voices
            case .meeting: systemAudio
            case .commands: controls
            default: true
            }
        }
    }

    var title: String {
        switch self {
        case .people: L10n.mac("People talk around you")
        case .quiet: L10n.mac("You have to be quiet")
        case .screen: L10n.mac("You want to show something")
        case .meeting: L10n.mac("You have a meeting")
        case .languages: L10n.mac("You mix two languages")
        case .name: L10n.mac("A name comes out wrong")
        case .file: L10n.mac("You have a recording already")
        case .commands: L10n.mac("You want to say it instead of pressing a key")
        }
    }

    var symbol: String {
        switch self {
        case .people: "person.wave.2"
        case .quiet: "waveform"
        case .screen: "display"
        case .meeting: "person.2"
        case .languages: "globe"
        case .name: "book"
        case .file: "waveform.badge.plus"
        case .commands: "command"
        }
    }

    var searchWords: [String] {
        switch self {
        case .people:
            [HearsChoice.onlyMe.title(), L10n.mac("In a café"), L10n.mac("Test it in café noise"),
             L10n.mac("Leaves out most of what others say."), "noise", "café", "others"]
        case .quiet: [L10n.mac("Whisper"), L10n.mac("Whisper, and Ramble writes it."), "quiet", "whisper"]
        case .screen: [L10n.mac("Record the screen"), "screen"]
        case .meeting: [L10n.mac("Meeting or call"), L10n.mac("With this Mac’s sound")]
        case .languages: [L10n.mac("25 languages"), L10n.mac("Start in one language and finish in another.")]
        case .name: [L10n.tr("Dictionary")]
        case .file: [L10n.tr("Import audio or video…"), L10n.mac("From a file…")]
        case .commands: [L10n.mac("Voice controls")]
        }
    }
}

extension AppState {
    var situations: [Situation] {
        Situation.rows(voices: isDiarizationModelAvailable, systemAudio: systemAudioMode != .unsupported,
                       controls: VoiceControlSheet.menuTitle(for: L10n.shared.language) != nil)
    }

    func route(to feature: ReleaseTry) -> WindowRequest {
        switch feature {
        case .screen: .page(.recordScreen)
        case .whisper: aroundFacts.trying(.whisper)
        case .onlyMe: aroundFacts.trying(.nearby)
        case .lips:
            if !microphoneGranted || !accessibilityGranted || screenCameraPermission.needsSettings {
                .setting(.permissions)
            } else if !aroundFacts.knowsTheWords {
                .setting(.speechModel)
            } else if isOn(.lips) {
                .tryIt(.lips)
            } else {
                turn(.lips, on: true) ?? .tryIt(.lips)
            }
        }
    }
}

struct WhatsNewSheet: View {
    var state: AppState
    let window: WindowModel
    @State var confirmsMeeting = false
    @State private var rowsHeight: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var focused: Situation?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Situation.heading)
                .written(WindowType.title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(state.situations, id: \.self) { item in
                            if item != state.situations.first { Hairline() }
                            row(item).id(item)
                        }
                    }
                    .padding(.horizontal, 4)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { rowsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(370, rowsHeight > 0 ? rowsHeight : 370))
                .task {
                    guard let item = window.pointedSituation else { return }
                    proxy.scrollTo(item, anchor: .center)
                    focused = item
                }
            }
            Button(L10n.tr("Done")) { close() }
                .buttonStyle(.pill(.ink))
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .calmSheet(width: 570)
        .onExitCommand { close() }
        .followingInterfaceLanguage()
    }

    private func row(_ item: Situation) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(item.title)
                .written(WindowType.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($focused, equals: item)
            if state.pendingTries.contains(where: { $0.situation == item && state.applies($0) }) {
                Text(L10n.mac("New")).written(WindowType.tiny, Bauspiel.Palette.secondary).fixedSize()
            }
            Spacer(minLength: 0)
            actions(item)
                .fixedSize()
                .disabled(state.isRecordingForVoiceOffer)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background { RowGlow(isShown: window.pointedSituation == item, isStrong: true) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func actions(_ item: Situation) -> some View {
        switch item {
        case .people where state.turnsAtOnce(.onlyMe):
            Toggle(HearsChoice.onlyMe.title(), isOn: Binding(
                get: { state.isOn(.onlyMe) },
                set: { _ = state.turn(.onlyMe, on: $0) }
            ))
            .toggleStyle(.switch)
            .fixedSize()
        case .quiet:
            if state.canExplainLips {
                Button(ReadsMyLipsCopy.title) { open(.lips) }
                    .buttonStyle(.pill(.quiet))
                    .fixedSize()
                    .accessibilityHint(ReleaseTry.lips.benefit)
            }
            action(item) { open(.whisper) }
        case .people: action(item) { open(.onlyMe) }
        case .screen: action(item) { open(.screen) }
        case .languages: action(item) { close(then: state.aroundFacts.trying(.languages)) }
        case .name: action(item) { close(then: .page(.dictionary)) }
        case .file:
            action(item) {
                window.chooseAfterGuide = true
                close()
            }
        case .commands: action(item) { close(then: .voiceControl) }
        case .meeting:
            if confirmsMeeting {
                Button(L10n.mac("Start meeting recording")) {
                    close()
                    state.startRecording()
                }
                .buttonStyle(.pill(.ink))
                .fixedSize(horizontal: false, vertical: true)
            } else {
                action(item) { confirmsMeeting = true }
            }
        }
    }

    private func action(_ item: Situation, act: @escaping () -> Void) -> some View {
        let title = missing(for: item) ?? L10n.mac("Try it")
        return Button(title, action: {
            if let setting = needs(item) { close(then: .setting(setting)) } else { act() }
        })
        .buttonStyle(.pill(.soft))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(item.title + ", " + title)
    }

    private func needs(_ item: Situation) -> Setting? {
        if item == .screen || item == .name { return nil }
        if item != .file && !state.microphoneGranted { return .permissions }
        if item == .meeting {
            return PermissionsPlan.needsPerson(state.systemAudioPermission) ? .permissions : nil
        }
        return state.aroundFacts.knowsTheWords ? nil : .speechModel
    }

    private func missing(for item: Situation) -> String? {
        if let setting = needs(item) { return setting.title }
        if item == .people, !state.diarizationModelState.isReady {
            return state.voiceModelStatus?.progressLabel ?? VoiceOffer.size(state.diarizationModelMegabytes)
        }
        return nil
    }

    private func open(_ feature: ReleaseTry) {
        state.tried(feature)
        close(then: state.route(to: feature))
    }

    private func close(then request: WindowRequest? = nil) {
        window.pendingAfterWhatsNew = request
        window.isWhatsNewPresented = false
        dismiss()
    }
}
