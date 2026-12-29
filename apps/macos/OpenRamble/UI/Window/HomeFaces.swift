import DictationCore
import LocalASR
import SwiftUI

// The two things on Home that are the person's own choice: whose voice counts, and
// the camera. Everything that they need comes with the switch.

/// The one thing that the lips wait for, and what helps.
enum LipsHelp: Equatable {
    case nothing
    case camera
    case fetching(OneDownload)
    case failed(String)
    case download(megabytes: Int)
    /// They count only beside a voice that Ramble knows and follows.
    case onlyMe
    /// The last whisper went in without them.
    case tooBusy
    case ready
    /// Something else is missing, by its name.
    case other(String)

    /// Whether the lips take part in the next dictation. Until their reader is here the camera stays
    /// shut, and the picture is as still as with the switch off.
    var letsThemBeRead: Bool {
        switch self {
        case .nothing, .tooBusy, .ready: true
        case .camera, .fetching, .failed, .download, .onlyMe, .other: false
        }
    }

    /// Whether the button of the lips also fetches the better English. Then no other row
    /// offers the same download beside it.
    var bringsTheEnglish: Bool {
        switch self {
        case .download, .fetching, .failed: true
        case .nothing, .camera, .onlyMe, .tooBusy, .ready, .other: false
        }
    }

    struct Facts: Equatable {
        var isOn = true
        var isCameraRefused = false
        var download = OneDownload()
        var needsOnlyMe = false
        var wasLate = false
        var isReady = false
        var missing: String?
    }

    init(_ facts: Facts) {
        self = if !facts.isOn {
            .nothing
        } else if facts.isCameraRefused {
            .camera
        } else if facts.download.isOnItsWay {
            .fetching(facts.download)
        } else if let problem = facts.download.problem {
            .failed(problem)
        } else if facts.download.missing > 0 {
            .download(megabytes: VoiceBundleSummary.megabytes(facts.download.missing))
        } else if facts.needsOnlyMe {
            .onlyMe
        } else if facts.wasLate {
            .tooBusy
        } else if facts.isReady {
            .ready
        } else {
            facts.missing.map(LipsHelp.other) ?? .nothing
        }
    }
}

/// Several files that somebody wanted with one click.
struct OneDownload: Equatable {
    var received: Int64 = 0
    var total: Int64 = 0
    /// What nobody has asked for yet.
    var missing: Int64 = 0
    var isOnItsWay = false
    var isChecking = false
    var problem: String?

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    var label: String {
        if isChecking { return L10n.tr("Verifying download") }
        return L10n.tr(
            "%@ of %@ MB", String(VoiceBundleSummary.megabytes(received)), String(VoiceBundleSummary.megabytes(total))
        )
    }
}

/// What the first click on "Read my lips" says before anything happens: the camera,
/// how much comes, and what "Only me" has to do with it. Each only where it is so.
struct LipsQuestion: Equatable {
    /// What the person does before it helps.
    enum First: Equatable {
        case nothing
        /// The page of the voice, in their own language.
        case voice
        /// `ReadingLesson`: the voice, the whisper and the mouth.
        case sixLines
        /// The same, and the voice is known.
        case threeWhispers

        init(_ request: WindowRequest?, knowsVoice: Bool) {
            self = switch request {
            case nil: .nothing
            case .tryIt(.reading): knowsVoice ? .threeWhispers : .sixLines
            default: .voice
            }
        }

        fileprivate func words(isOnlyMe: Bool, _ language: AppLanguage?) -> String? {
            switch self {
            case .voice: L10n.mac("First read a few lines aloud, so that Ramble knows you.", language: language)
            case .sixLines:
                L10n.mac("First read six short lines in English, three of them whispered, so that Ramble knows you.", language: language)
            case .threeWhispers:
                L10n.mac("First whisper three short lines in English, so that Ramble knows your whisper.", language: language)
            case .nothing:
                isOnlyMe ? nil : LipsQuestion.alsoOnlyMe(language: language)
            }
        }
    }

    let words: String

    /// The whole of what happens to "Only me", said on its own where that is all that is new.
    static func alsoOnlyMe(language: AppLanguage? = nil) -> String {
        L10n.mac("This also turns on “%@”.", HearsChoice.onlyMe.title(language: language), language: language)
    }

    init?(bytes: Int64, asksForCamera: Bool, isOnlyMe: Bool, first: First, language: AppLanguage? = nil) {
        guard bytes > 0 || asksForCamera || first != .nothing else { return nil }
        let size = bytes.formatted(.byteCount(style: .file).locale((language ?? L10n.shared.language).locale))
        words = [
            ReadsMyLipsCopy.whatFor(language: language),
            L10n.mac("The camera is on only while you hold the key, and no picture is saved.", language: language),
            bytes > 0 ? L10n.mac("One download, %@.", size, language: language) : nil,
            first.words(isOnlyMe: isOnlyMe, language),
        ].compactMap(\.self).joined(separator: " ")
    }
}

/// Which of the two stand on Home, and how tall their pictures are.
enum HomeFaces {
    static let gap: CGFloat = 12
    static let widest: CGFloat = 340

    /// In a low window the pictures give way to what needs the person: a card above
    /// them, and what the lips ask or wait for.
    static func picture(in sheet: CGFloat, hasCard: Bool, hasMore: Bool = false) -> CGFloat? {
        switch sheet - (hasCard ? 190 : 0) - (hasMore ? 50 : 0) {
        case 640...: 124
        case 560...: 88
        default: nil
        }
    }
}

struct HomeFacesView: View {
    var state: AppState
    let window: WindowModel
    /// How tall the sheet is, and whether a card stands above these two.
    let sheet: CGFloat
    let hasCard: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let hasOnlyMe = state.has(.onlyMe)
        let hasLips = state.has(.lips)
        let help = hasLips ? state.lipsHelp : .nothing
        let picture = HomeFaces.picture(
            in: sheet, hasCard: hasCard, hasMore: window.asksAboutLips || help != .nothing
        )
        VStack(alignment: .leading, spacing: HomeFaces.gap) {
            HStack(alignment: .top, spacing: HomeFaces.gap) {
                if hasOnlyMe { onlyMe(picture) }
                if hasLips { lips(picture, help) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(state.dictationState != .idle)
            if window.asksAboutLips, let question = state.lipsQuestion {
                LipsAsk(words: question.words) {
                    window.asksAboutLips = false
                    turnOnLips()
                } no: {
                    window.asksAboutLips = false
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 2 * HomeFaces.widest + HomeFaces.gap, alignment: .leading)
        .padding(.top, hasOnlyMe || hasLips ? 26 : 0)
        .animation(still ? nil : Bauspiel.Motion.move, value: window.asksAboutLips)
        .animation(still ? nil : Bauspiel.Motion.move, value: picture)
    }

    private func onlyMe(_ picture: CGFloat?) -> some View {
        FaceCard(
            title: HearsChoice.onlyMe.title(),
            line: L10n.mac("Leaves out most of what others say."),
            say: say(.onlyMe),
            picture: .voices, tall: picture,
            isOn: state.isOn(.onlyMe), isAlive: state.isOn(.onlyMe)
        ) { turn(.onlyMe, on: $0) } foot: { EmptyView() }
    }

    private func lips(_ picture: CGFloat?, _ help: LipsHelp) -> some View {
        FaceCard(
            title: ReadsMyLipsCopy.title,
            line: ReadsMyLipsCopy.how(isSoundless: state.isTrying(.onlyLips)),
            say: say(.lips),
            picture: .mouth, tall: picture,
            isOn: state.isOn(.lips) || window.asksAboutLips, isAlive: state.isOn(.lips) && help.letsThemBeRead
        ) { turn(.lips, on: $0) } foot: {
            LipsFoot(state: state, window: window, help: help, turnOn: turnOnLips)
        }
    }

    /// A voice that nobody has taught yet is taught first, and before the camera opens and
    /// anything is downloaded, the lips say so.
    private func turn(_ one: MainSwitch, on: Bool) {
        if one == .lips { window.asksAboutLips = false }
        if let first = state.turn(one, on: on) { window.carryOut(first) }
    }

    private func turnOnLips() {
        if let first = state.turnOnLips() { window.carryOut(first) }
    }

    /// Once it takes no more than a word, that word stands there.
    private func say(_ one: MainSwitch) -> String? {
        state.turnsAtOnce(one) ? one.alsoSay(turnsOn: !state.isOn(one)) : nil
    }
}

/// A picture, a name with its switch, and one line. The whole card is the switch.
private struct FaceCard<Foot: View>: View {
    let title: String
    let line: String
    let say: String?
    let picture: ReedPicture
    let tall: CGFloat?
    let isOn: Bool
    /// Whether the picture shows what the switch brings.
    let isAlive: Bool
    let turn: (Bool) -> Void
    @ViewBuilder let foot: () -> Foot
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tall {
                ReedPictureView(picture, isOn: isAlive, isHovered: isHovered)
                    .frame(height: tall)
                    .padding(.bottom, 12)
            }
            HStack(spacing: 8) {
                Text(title).written(WindowType.lead).accessibilityHidden(true)
                Spacer(minLength: 0)
                Toggle(title, isOn: Binding(get: { isOn }, set: turn))
                    .toggleStyle(BlockSwitchStyle())
                    .accessibilityHint(line)
            }
            Text(line)
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
                .accessibilityHidden(true)
            if let say {
                Text(say)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            foot()
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 14))
        .frame(maxWidth: HomeFaces.widest, maxHeight: .infinity, alignment: .topLeading)
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: 24, style: .continuous))
        .contentShape(.rect(cornerRadius: 24, style: .continuous))
        .onTapGesture { if isEnabled { turn(!isOn) } }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// What the lips wait for, with the button that helps.
struct LipsFoot: View {
    var state: AppState
    let window: WindowModel
    let help: LipsHelp
    let turnOn: () -> Void

    var body: some View {
        if help != .nothing {
            VStack(alignment: .leading, spacing: 8) { parts }
                .padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .saysAloud(problem)
        }
    }

    private var problem: String? {
        if case let .failed(problem) = help { problem } else { nil }
    }

    @ViewBuilder
    private var parts: some View {
        if let words = help.words(refusal: state.lipsCameraRefusal) {
            Text(words).written(WindowType.small).fixedSize(horizontal: false, vertical: true)
        }
        switch help {
        case let .fetching(download): DownloadBar(name: ReadsMyLipsCopy.title, download: download)
        case .onlyMe: Button(L10n.tr("Turn on"), action: turnOn).buttonStyle(.pill)
        default: LipsButton(state: state, window: window, help: help)
        }
    }

}

private struct DownloadBar: View {
    let name: String
    let download: OneDownload

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: download.fraction)
                .progressViewStyle(.linear)
                .tint(Bauspiel.Palette.ink)
            Text(download.label).written(WindowType.small, Bauspiel.Palette.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(download.label)
    }
}

/// Under Home's sentence while the better English comes. Whispering has no switch, so this is
/// the one place that says what the download is for, and it goes when it is here.
struct WhispersGetBetter: View {
    var state: AppState

    var body: some View {
        if let download = state.whisperGetsBetter {
            let words = download.isOnItsWay ? L10n.mac("Whispering works. With this download it gets better.") : download.problem
            VStack(alignment: .leading, spacing: 8) {
                if let words {
                    Text(words)
                        .written(WindowType.text, Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if download.isOnItsWay {
                    DownloadBar(name: words ?? "", download: download)
                } else {
                    Button(L10n.tr("Try again")) { state.switchOnModel(for: .english) }.buttonStyle(.pill)
                }
            }
            .frame(maxWidth: HomeFaces.widest, alignment: .leading)
            .padding(.top, 20)
            .saysAloud(download.isOnItsWay ? nil : download.problem)
        }
    }
}

extension LipsHelp {
    /// What there is to say about it, or nil where its button says it all.
    func words(refusal: ScreenRecordingSetupIssue?) -> String? {
        switch self {
        case .nothing, .fetching, .download, .ready: nil
        case .camera: refusal?.title
        case let .failed(problem): problem
        case .onlyMe: L10n.mac("Works together with “%@”.", HearsChoice.onlyMe.title())
        case .tooBusy: ReadsMyLipsCopy.tooBusy()
        case let .other(missing): missing
        }
    }
}

/// The one button that helps the lips, the same on Home, in Settings and after the voice was taught.
struct LipsButton: View {
    var state: AppState
    let window: WindowModel
    let help: LipsHelp

    var body: some View {
        switch help {
        case .camera:
            if let settings = state.lipsCameraRefusal?.settingsTitle {
                Button(settings) { state.openCameraSettings() }.buttonStyle(.pill)
            }
        case .failed:
            Button(L10n.tr("Try again"), action: state.fetchLipsModels).buttonStyle(.pill)
        case let .download(megabytes):
            Button(L10n.mac("Download · %@ MB", String(megabytes)), action: state.fetchLipsModels).buttonStyle(.pill)
        case .onlyMe: VoiceForTheLips(state: state) { window.carryOut($0) }
        case .ready: TryItButton(state: state, window: window, scene: .lips)
        case .nothing, .fetching, .tooBusy, .other: EmptyView()
        }
    }
}

/// Said once, before the camera opens and anything is downloaded.
private struct LipsAsk: View {
    let words: String
    let yes: () -> Void
    let no: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(words)
                .written(WindowType.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(L10n.tr("Turn on"), action: yes).buttonStyle(.pill(.ink))
                Button(L10n.tr("Not now"), action: no).buttonStyle(.pill(.quiet))
            }
            .fixedSize()
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}
