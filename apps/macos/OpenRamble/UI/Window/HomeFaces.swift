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
    /// They work, and Ramble may not learn them yet (`lipsMayLearn`).
    case mayLearn
    /// Something else is missing, by its name.
    case other(String)

    /// Whether the lips take part in the next dictation. Until their reader is here the camera stays
    /// shut, and the picture is as still as with the switch off.
    var letsThemBeRead: Bool {
        switch self {
        case .nothing, .tooBusy, .ready, .mayLearn: true
        case .camera, .fetching, .failed, .download, .onlyMe, .other: false
        }
    }

    /// It asks for a click, so it may not end under the days.
    var needsTheClick: Bool {
        switch self {
        case .camera, .failed, .download, .onlyMe, .mayLearn: true
        case .nothing, .fetching, .tooBusy, .ready, .other: false
        }
    }

    /// Whether the button of the lips also fetches the better English. Then no other row
    /// offers the same download beside it.
    var bringsTheEnglish: Bool {
        switch self {
        case .download, .fetching, .failed: true
        case .nothing, .camera, .onlyMe, .tooBusy, .ready, .mayLearn, .other: false
        }
    }

    struct Facts: Equatable {
        var isOn = true
        var isCameraRefused = false
        var download = OneDownload()
        var needsOnlyMe = false
        var wasLate = false
        var isReady = false
        var asksToLearn = false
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
            facts.asksToLearn ? .mayLearn : .ready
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

        fileprivate func words(_ language: AppLanguage?) -> String? {
            switch self {
            case .voice: L10n.mac("First read a few lines aloud, so that Ramble knows you.", language: language)
            case .sixLines:
                L10n.mac("First read a few short lines in English, some of them whispered, so that Ramble knows you.", language: language)
            case .threeWhispers:
                L10n.mac("First whisper a few short lines in English, so that Ramble knows your whisper.", language: language)
            case .nothing: nil
            }
        }

        /// Whoever teaches their voice now does it for "Only me". Whoever has taught it chose
        /// "Everyone", and hears what becomes of that.
        fileprivate var knowsVoice: Bool { self == .nothing || self == .threeWhispers }
    }

    let words: String
    /// Whoever says yes to it also lets Ramble learn their lips (`AppState.lipsMayLearn`).
    let willLearn: Bool

    /// The whole of what happens to "Only me", said on its own where that is all that is new.
    static func alsoOnlyMe(language: AppLanguage? = nil) -> String {
        L10n.mac("This also turns on “%@”.", HearsChoice.onlyMe.title(language: language), language: language)
    }

    init?(
        bytes: Int64, asksForCamera: Bool, isOnlyMe: Bool, first: First, willLearn: Bool = false, language: AppLanguage? = nil
    ) {
        guard bytes > 0 || asksForCamera || willLearn || first != .nothing else { return nil }
        self.willLearn = willLearn
        let size = bytes.formatted(.byteCount(style: .file).locale((language ?? L10n.shared.language).locale))
        words = [
            ReadsMyLipsCopy.whatFor(language: language),
            L10n.mac("The camera is on only while you hold the key, and no picture is saved.", language: language),
            willLearn ? ReadsMyLipsCopy.learns(language: language) : nil,
            bytes > 0 ? L10n.mac("One download, %@.", size, language: language) : nil,
            first.words(language),
            isOnlyMe || !first.knowsVoice ? nil : Self.alsoOnlyMe(language: language),
        ].compactMap(\.self).joined(separator: " ")
    }
}

/// Which of the two stand on Home, and how tall their pictures are.
enum HomeFaces {
    static let gap: CGFloat = 12
    static let widest: CGFloat = 340
    static let top: CGFloat = 26
    static let inside = EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 14)
    static let underPicture: CGFloat = 12
    /// Lower than this a picture shows nothing.
    static let lowest: CGFloat = 56

    /// In a low window the pictures give way to what needs the person: a card above
    /// them, and what the lips ask or wait for. They give way to the words, too, which are
    /// longer in most languages than in English: `above` is how tall the page is over the two,
    /// and `words` how tall the words of the taller one are, once that is known.
    static func picture(
        in sheet: CGFloat, hasCard: Bool, hasMore: Bool = false, above: CGFloat? = nil, words: CGFloat? = nil
    ) -> CGFloat? {
        let most: CGFloat
        switch sheet - (hasCard ? 190 : 0) - (hasMore ? 50 : 0) {
        case 640...: most = 124
        case 560...: most = 88
        default: return nil
        }
        guard let above, let words else { return most }
        let around = top + inside.top + underPicture + inside.bottom + HomeLayout.end
        let room = (HomeLayout.room(in: sheet) - above - words - around).rounded(.down)
        return room < lowest ? nil : min(most, room)
    }
}

struct HomeFacesView: View {
    var state: AppState
    let window: WindowModel
    /// How tall the sheet is, and whether a card stands above these two.
    let sheet: CGSize
    let hasCard: Bool
    /// How tall the page is over them, once that is known.
    let above: CGFloat?
    /// How tall the words of each are. The pictures get what they leave.
    @State private var words: [MainSwitch: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let hasOnlyMe = state.has(.onlyMe)
        let hasLips = state.has(.lips)
        let help = hasLips ? state.lipsHelp : .nothing
        let shown = [hasOnlyMe ? words[.onlyMe] : 0, hasLips ? words[.lips] : 0]
        let picture = HomeFaces.picture(
            in: sheet.height, hasCard: hasCard, hasMore: window.asksAboutLips || help != .nothing,
            above: above, words: shown.contains(nil) ? nil : shown.compactMap(\.self).max()
        )
        VStack(alignment: .leading, spacing: HomeFaces.gap) {
            HStack(alignment: .top, spacing: HomeFaces.gap) {
                if hasOnlyMe { onlyMe(picture) }
                if hasLips { lips(picture, help) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(state.dictationState != .idle)
            if window.asksAboutLips, let question = state.lipsQuestion {
                LipsAsk(words: question.words, isTight: sheet.width < 700) {
                    window.asksAboutLips = false
                    if question.willLearn { state.lipsMayLearn = true }
                    turnOnLips()
                } no: {
                    window.asksAboutLips = false
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 2 * HomeFaces.widest + HomeFaces.gap, alignment: .leading)
        .padding(.top, hasOnlyMe || hasLips ? HomeFaces.top : 0)
        .animation(still ? nil : Bauspiel.Motion.move, value: window.asksAboutLips)
        .animation(still ? nil : Bauspiel.Motion.move, value: picture)
    }

    private func onlyMe(_ picture: CGFloat?) -> some View {
        FaceCard(
            title: HearsChoice.onlyMe.title(),
            line: L10n.mac("Leaves out most of what others say."),
            say: say(.onlyMe),
            picture: .voices, tall: picture,
            isOn: state.isOn(.onlyMe), isAlive: state.isOn(.onlyMe),
            measured: { measured(.onlyMe, $0) }
        ) { turn(.onlyMe, on: $0) } foot: { EmptyView() }
    }

    private func lips(_ picture: CGFloat?, _ help: LipsHelp) -> some View {
        FaceCard(
            title: ReadsMyLipsCopy.title,
            line: ReadsMyLipsCopy.how(isSoundless: state.isTrying(.onlyLips)),
            say: say(.lips),
            picture: .mouth, tall: picture,
            isOn: state.isOn(.lips) || window.asksAboutLips, isAlive: state.isOn(.lips) && help.letsThemBeRead,
            measured: { measured(.lips, $0) }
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
    /// The whole sentence, also on two lines: without its beginning, "Ramble, everyone" under a
    /// switch that is on reads like the opposite.
    private func say(_ one: MainSwitch) -> String? {
        guard state.turnsAtOnce(one) else { return nil }
        return one.alsoSay(turnsOn: !state.isOn(one))
    }

    /// The page opens with it, so nothing moves.
    private func measured(_ one: MainSwitch, _ height: CGFloat) {
        guard words[one] != height else { return }
        var atOnce = Transaction()
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { words[one] = height }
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
    /// How tall everything under the picture is.
    let measured: (CGFloat) -> Void
    let turn: (Bool) -> Void
    @ViewBuilder let foot: () -> Foot
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tall {
                ReedPictureView(picture, isOn: isAlive, isHovered: isHovered)
                    .frame(height: tall)
                    .padding(.bottom, HomeFaces.underPicture)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(title).written(WindowType.lead).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Toggle(title, isOn: Binding(get: { isOn }, set: { turn($0) }))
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
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0) }
        }
        .padding(HomeFaces.inside)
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
            let words = download.isOnItsWay ? L10n.mac("Whispering works. This download makes it better in English.") : download.problem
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
        case .mayLearn: ReadsMyLipsCopy.mayLearn()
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
        case .mayLearn:
            HStack(spacing: 8) {
                Button(L10n.tr("Allow")) { state.lipsMayLearn = true }
                Button(L10n.tr("No")) { state.lipsMayLearn = false }
            }
            .buttonStyle(.pill)
        case .nothing, .fetching, .tooBusy, .other: EmptyView()
        }
    }
}

/// Said once, before the camera opens and anything is downloaded.
private struct LipsAsk: View {
    let words: String
    /// Beside the buttons the words would become a tall, narrow column.
    let isTight: Bool
    let yes: () -> Void
    let no: () -> Void

    var body: some View {
        let layout = isTight
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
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
