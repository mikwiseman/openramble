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
            L10n.mac("The camera is on only while you dictate, and no picture is saved.", language: language),
            willLearn ? ReadsMyLipsCopy.learns(language: language) : nil,
            bytes > 0 ? L10n.mac("One download, %@.", size, language: language) : nil,
            first.words(language),
            isOnlyMe || !first.knowsVoice ? nil : Self.alsoOnlyMe(language: language),
        ].compactMap(\.self).joined(separator: " ")
    }
}

/// The two cards and what they measure.
enum HomeFaces {
    static let gap: CGFloat = 12
    static let widest: CGFloat = 368
    static let inside: CGFloat = 16
    static let underPicture: CGFloat = 12
    /// Over what stands at the foot of a card.
    static let overFoot: CGFloat = 10
    static let tallest: CGFloat = 124
    /// Lower than this a picture shows nothing.
    static let lowest: CGFloat = 56
    /// Small words in a card are no wider if that costs them no line: then no single word is left
    /// over in the last.
    static let line: CGFloat = 240

    /// The picture of a card that stands alone is beside its words, and larger where the page is
    /// wide.
    struct Beside: Equatable {
        let size: CGSize
        let zoom: CGFloat

        init(isNarrow: Bool) {
            (size, zoom) = isNarrow ? (CGSize(width: 208, height: 84), 0.68) : (CGSize(width: 256, height: 104), 0.84)
        }

        /// The strokes begin a little inside their picture. Moved out by this and with this more air
        /// at the other end, they are as far from the edge of the card as its switch.
        static let outwards: CGFloat = 7
        static let atTheEnd: CGFloat = 13
    }

    /// How tall the words of each card are and what stands at its foot, and the question of the
    /// lips. The pictures get what these leave.
    struct Heights: Equatable {
        var words: [MainSwitch: CGFloat] = [:]
        var feet: [MainSwitch: CGFloat] = [:]
        var question: CGFloat = 0

        /// The cards without their pictures, and the air over them, or `nil` until it is known.
        func whole(of shown: [MainSwitch], asks: Bool, isNarrow: Bool) -> CGFloat? {
            let heights = shown.compactMap { words[$0] }
            guard heights.count == shown.count else { return nil }
            guard let tallest = heights.max() else { return 0 }
            let inside = tallest + (shown.compactMap { feet[$0] }.max() ?? 0)
            let card = shown.count == 1 ? max(HomeFaces.Beside(isNarrow: isNarrow).size.height, inside) : inside
            return HomeLayout.betweenParts + 2 * HomeFaces.inside + card + (asks ? HomeFaces.gap + question : 0)
        }
    }
}

struct HomeFacesView: View {
    var state: AppState
    let window: WindowModel
    /// How tall the pictures are, or `nil` where they have no room.
    let picture: CGFloat?
    @Binding var heights: HomeFaces.Heights
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let hasOnlyMe = state.has(.onlyMe)
        let hasLips = state.has(.lips)
        let isAlone = hasOnlyMe != hasLips
        VStack(spacing: HomeFaces.gap) {
            HStack(alignment: .top, spacing: HomeFaces.gap) {
                if hasOnlyMe { onlyMe(isAlone: isAlone) }
                if hasLips { lips(isAlone: isAlone) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(state.dictationState != .idle)
            if window.asksAboutLips, let question = state.lipsQuestion {
                LipsAsk(words: question.words, isTight: shape.isNarrow) {
                    window.asksAboutLips = false
                    if question.willLearn { state.lipsMayLearn = true }
                    turnOnLips()
                } no: {
                    window.asksAboutLips = false
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.question = $0 }
                .transition(.opacity)
            }
        }
        .padding(.top, hasOnlyMe || hasLips ? HomeLayout.betweenParts : 0)
        .animation(still ? nil : Bauspiel.Motion.move, value: window.asksAboutLips)
    }

    private func onlyMe(isAlone: Bool) -> some View {
        FaceCard(
            one: .onlyMe, line: L10n.mac("Leaves out most of what others say."),
            picture: .voices, tall: picture, isAlone: isAlone,
            isOn: state.isOn(.onlyMe), isAlive: state.isOn(.onlyMe), heights: $heights
        ) { turn(.onlyMe, on: $0) } foot: {
            if state.turnsAtOnce(.onlyMe) {
                // As tall as the button beside it, also on two lines: nothing moves when it turns.
                SmallWords(MainSwitch.onlyMe.alsoSay(turnsOn: !state.isOn(.onlyMe)))
                    .frame(minHeight: WindowSize.pill)
                    .padding(.top, HomeFaces.overFoot)
            }
        }
    }

    private func lips(isAlone: Bool) -> some View {
        let help = state.lipsHelp
        return FaceCard(
            one: .lips, line: L10n.mac("Uses the camera to understand your whisper in English."),
            picture: .mouth, tall: picture, isAlone: isAlone,
            isOn: state.isOn(.lips) || window.asksAboutLips, isAlive: state.isOn(.lips) && help.letsThemBeRead,
            heights: $heights
        ) { turn(.lips, on: $0) } foot: {
            // Nothing is missing, but they can't be tried yet: then there is no foot, and no room for it.
            if help != .ready || state.mayTryLips {
                LipsFoot(state: state, window: window, help: help, turnOn: turnOnLips)
            }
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
}

/// A picture, a name with its switch, and one line. The whole card is the switch. A card that
/// stands alone is as wide as the page and lays them side by side.
private struct FaceCard<Foot: View>: View {
    let one: MainSwitch
    let line: String
    let picture: ReedPicture
    let tall: CGFloat?
    let isAlone: Bool
    let isOn: Bool
    /// Whether the picture shows what the switch brings.
    let isAlive: Bool
    @Binding var heights: HomeFaces.Heights
    let turn: (Bool) -> Void
    /// One more thing to know or to press. It begins at the same height in both cards.
    @ViewBuilder let foot: () -> Foot
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.windowShape) private var window

    var body: some View {
        VStack(spacing: 0) {
            if isAlone { row } else { column }
        }
        .padding(HomeFaces.inside)
        .frame(maxWidth: isAlone ? .infinity : HomeFaces.widest, maxHeight: .infinity, alignment: .topLeading)
        .modifier(Pane())
        .contentShape(.rect(cornerRadius: WindowSize.paneRadius, style: .continuous))
        .onTapGesture { if isEnabled { turn(!isOn) } }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let tall {
                ReedPictureView(picture, isOn: isAlive, isHovered: isHovered)
                    .frame(height: tall)
                    .padding(.bottom, HomeFaces.underPicture)
            }
            words
        }
    }

    private var row: some View {
        let drawing = HomeFaces.Beside(isNarrow: window.isNarrow)
        return HStack(spacing: 16) {
            ReedPictureView(picture, isOn: isAlive, isHovered: isHovered, zoom: drawing.zoom)
                .frame(width: drawing.size.width, height: drawing.size.height)
            words
        }
        .padding(.leading, -HomeFaces.Beside.outwards)
        .padding(.trailing, HomeFaces.Beside.atTheEnd)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(one.title()).bauspiel(WindowType.lead, weight: .medium).accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Toggle(one.title(), isOn: Binding(get: { isOn }, set: { turn($0) }))
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityHint(line)
                }
                SmallWords(line).accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in atOnce { heights.words[one] = height } }
            .frame(minHeight: isAlone ? nil : heights.words.values.max(), alignment: .top)
            // One view also while it holds nothing, so that this is measured too.
            VStack(alignment: .leading, spacing: 0) { foot() }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in atOnce { heights.feet[one] = height } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The page opens with what it measures, so nothing moves.
    private func atOnce(_ change: () -> Void) {
        var how = Transaction()
        how.disablesAnimations = true
        withTransaction(how, change)
    }
}

/// The small grey words of a card.
private struct SmallWords: View {
    let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        EvenLines { Text(words).written(WindowType.small, Bauspiel.Palette.secondary) }
    }
}

/// Lines no wider than `HomeFaces.line` where that costs none, and else as wide as there is room.
private struct EvenLines: Layout {
    private func offer(_ words: LayoutSubview, in width: CGFloat) -> ProposedViewSize {
        let whole = ProposedViewSize(width: width, height: nil)
        let even = ProposedViewSize(width: min(width, HomeFaces.line), height: nil)
        return words.sizeThatFits(even).height > words.sizeThatFits(whole).height ? whole : even
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? HomeFaces.widest
        return CGSize(width: width, height: subviews.first.map { $0.sizeThatFits(offer($0, in: width)).height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let words = subviews.first else { return }
        words.place(at: bounds.origin, anchor: .topLeading, proposal: offer(words, in: bounds.width))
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
                .padding(.top, HomeFaces.overFoot)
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
    var side = HorizontalAlignment.leading

    var body: some View {
        VStack(alignment: side, spacing: 4) {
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
            VStack(spacing: 10) {
                if let words {
                    Text(words)
                        .written(WindowType.text, Bauspiel.Palette.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if download.isOnItsWay {
                    DownloadBar(name: words ?? "", download: download, side: .center)
                } else {
                    Button(L10n.tr("Try again")) { state.switchOnModel(for: .english) }.buttonStyle(.pill)
                }
            }
            .frame(maxWidth: HomeFaces.widest)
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
        .padding(HomeFaces.inside)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Pane())
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}
