import DictationCore
import SwiftUI

/// What Ramble does in one sentence, the two things that are the person's own choice, and how much
/// was said so far, in one group a little above the middle. While the person speaks the words come
/// under the sentence.
struct HomePage: View {
    var state: AppState
    let window: WindowModel
    @State private var microphones = Microphones()
    @State private var need: HomeNeed?
    @State private var days: HomeDays?
    /// How tall the group is while nobody speaks, and the part of it over the cards.
    @State private var whole: CGFloat?
    @State private var above: CGFloat?
    /// What is said under the sentence now, which comes and goes.
    @State private var said: CGFloat = 0
    @State private var cards = HomeFaces.Heights()
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let isTaking = state.dictationState != .idle
        GeometryReader { place in
            let fit = self.fit(in: place.size.height)
            ScrollView {
                AboveTheMiddle(
                    page: place.size.height, top: shape.top, under: HomeLayout.under(lift: shape.lift),
                    // The sentence stays where it is when the words begin.
                    standsAs: isTaking ? whole : nil, passing: said
                ) {
                    group(fit, isTaking: isTaking)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .clipShape(HomeGlimpse(shape))
            .animation(still ? nil : Bauspiel.Motion.move, value: fit)
            .animation(still ? nil : Bauspiel.Motion.move, value: said)
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: isTaking)
        .animation(still ? nil : Bauspiel.Motion.move, value: need)
        .animation(still ? nil : Bauspiel.Motion.move, value: state.visibleTry)
        .background { NeedWatch(state: state, need: $need) }
        .background { NumbersWatch(state: state, days: $days) }
        .watches(microphones, of: state)
    }

    private func group(_ fit: HomeFit, isTaking: Bool) -> some View {
        VStack(spacing: 0) {
            start(isTaking: isTaking)
                .onGeometryChange(for: CGFloat?.self) { isTaking ? nil : $0.size.height } action: { new in
                    if let new { atFirstAtOnce(above == nil) { above = new } }
                }
            HomeFacesView(state: state, window: window, picture: fit.picture, heights: $cards)
            if !isTaking {
                if let numbers = days?.numbers {
                    VStack(spacing: 4) {
                        if numbers.words > 0 {
                            HomeNumbers(numbers: numbers) { window.openNumbers(.days) }
                        }
                        if Discovery.showsGuide(after: state.rambleStats.totalTakes) {
                            Button(Situation.heading) { window.carryOut(.whatsNew) }
                                .buttonStyle(.pill(.quiet))
                                .foregroundStyle(Bauspiel.Palette.secondary)
                        } else {
                            WhereItTypes()
                        }
                    }
                    .padding(.top, HomeLayout.overNumbers)
                    .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: HomeLayout.width)
        .padding(.horizontal, shape.side)
        // Measured again when the person is done: the card may have gone meanwhile.
        .onGeometryChange(for: CGFloat?.self) { isTaking ? nil : $0.size.height } action: { new in
            if let new { whole = new }
        }
    }

    /// What waits for the person, the sentence, and what is said about it.
    private func start(isTaking: Bool) -> some View {
        VStack(spacing: 0) {
            if let need, need != .betterModel(.offered) || !state.isRecordingForVoiceOffer {
                // While somebody speaks it only fades, so that the sentence under it stays.
                NeedCard(state: state, need: need)
                    .padding(.bottom, HomeLayout.betweenParts)
                    .opacity(isTaking ? 0 : 1)
                    .allowsHitTesting(!isTaking)
                    .accessibilityHidden(isTaking)
                    .transition(.opacity)
            }
            HomeSentence(state: state)
            UnderSentence(state: state, microphones: microphones, isTaking: isTaking, mayOffer: need == nil && !window.asksAboutLips && !window.isWhatsNewPresented && !window.isVoiceControlPresented)
                .onGeometryChange(for: CGFloat?.self) { isTaking ? nil : $0.size.height } action: { new in
                    if let new { said = new }
                }
            if !isTaking { WhispersGetBetter(state: state) }
            if !isTaking, need == nil, !window.asksAboutLips, !window.isWhatsNewPresented,
               !window.isVoiceControlPresented {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    if let feature = state.releaseToShow {
                        WhatsNewCard(state: state, window: window, feature: feature)
                            .id(feature)
                            .padding(.top, HomeLayout.betweenParts)
                            .transition(.opacity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func fit(in page: CGFloat) -> HomeFit {
        HomeFit(
            room: HomeLayout.room(in: page, top: shape.top, lift: shape.lift),
            above: above,
            cards: cards.whole(of: MainSwitch.allCases.filter { state.has($0) }, asks: window.asksAboutLips, isNarrow: shape.isNarrow),
            hasNumbers: days != nil
        )
    }

    /// The page opens with what it measures. After that a card came or went.
    private func atFirstAtOnce(_ isFirst: Bool, _ change: () -> Void) {
        var how = Transaction()
        how.disablesAnimations = isFirst
        withTransaction(how, change)
    }
}

/// Where Home is seen. Under the window's own buttons and under Record there are no words. On paper
/// they grow pale there, and here there is no paper, so they end. It is a plain rectangle and no
/// mask: glass sees nothing behind it from inside a mask.
private struct HomeGlimpse: Shape {
    let top: CGFloat
    let foot: CGFloat

    init(_ shape: WindowShape) {
        top = shape.isListBeside ? 0 : WindowSize.bar
        foot = shape.lift > 0 ? DockSize.foot + DockSize.height : 0
    }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(0, rect.height - top - foot)))
    }
}

/// Stands where the numbers will be for whoever has none yet.
private struct WhereItTypes: View {
    var body: some View {
        Text(L10n.mac("Ramble types where your cursor is, in any app."))
            .written(WindowType.text, Bauspiel.Palette.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: WindowSize.pill)
    }
}

// MARK: - Under the sentence

/// Only what has to be said: how a dictation ends, and a microphone that is missing or
/// silent. While the person speaks the words themselves come. Where all is well, one quiet
/// line may say what would make Ramble better for them.
private struct UnderSentence: View {
    var state: AppState
    let microphones: Microphones
    let isTaking: Bool
    /// Nothing over the sentence asks for something already.
    let mayOffer: Bool
    /// A dictation heard nothing, and why that may be.
    @State private var silence: String?
    /// The microphone stood low, and a click helps.
    @State private var isTooQuiet = false
    @State private var hasWords = false

    var body: some View {
        let showsWords = isTaking && hasWords
        ZStack(alignment: .top) {
            VStack(spacing: 14) {
                if let problem = microphones.missing ?? silence {
                    UnderLine(words: problem, sign: .need)
                } else if let told = state.louderMicrophone, !isTaking {
                    UnderLine(words: told, sign: .done)
                } else if let line = whileTaking {
                    UnderLine(words: line)
                } else if !isTaking, let unread = state.windowNotices.onHome {
                    UnreadLine(state: state, unread: unread).id(unread.id)
                } else if mayOffer, !isTaking, state.whisperGetsBetter == nil, state.russianGetsBetter == nil, let offer = state.shownHomeOffer {
                    OfferLine(state: state, offer: offer).id(offer.kind)
                }
                if isTooQuiet {
                    Button(MicrophoneLevel.turnUpTitle) { microphones.turnUp() }.buttonStyle(.pill)
                }
            }
            .opacity(showsWords ? 0 : 1)
            .accessibilityHidden(showsWords)
            if isTaking, let take = state.shownTake {
                WordsAsTheyCome(state: state, take: take, hasWords: $hasWords)
            }
        }
        .onChange(of: state.lastNotice) { _, notice in
            isTooQuiet = notice?.topic == .tooQuiet
            silence = isTooQuiet || notice?.topic == .noSound ? notice?.message : nil
        }
        // Turned up, here or in the Mac's settings: there is nothing to say any more.
        .onChange(of: microphones.level?.hasRoom) { _, hasRoom in if hasRoom == false, isTooQuiet { forget() } }
        // Also from 75% to a lesson at 95%, where there was no room before either.
        .onChange(of: state.louderMicrophone) { _, told in if told != nil { forget() } }
        // Words arrived: the microphone hears again. Another silent dictation
        // says nothing new, so it may not take the line away.
        .onChange(of: state.rambleStats.totalWords) { forget() }
        .onChange(of: state.inputDeviceUID) { forget() }
        .onChange(of: isTaking) { hasWords = false }
        .saysAloud(state.louderMicrophone)
    }

    private func forget() {
        silence = nil
        isTooQuiet = false
    }

    private var whileTaking: String? {
        HomeWords.whileTaking(state.dictationState, isHandsFree: state.isHandsFreeActive, key: state.hotkey.titleInSentence)
    }
}

private struct UnderLine: View {
    let words: String
    /// What it is, for what has to be read.
    var sign: Sign?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let sign {
                SignView(sign: sign, size: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }
            Text(words)
                .written(WindowType.lead, sign == nil ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Two short lines are read more easily than one from edge to edge.
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
    }
}

/// One sentence that nobody has to read now, and its button (plus an optional quiet dismissal).
private struct QuietLine: View {
    let words: String
    var sign: Sign?
    let verb: String
    var dismiss: (title: String, act: () -> Void)?
    let act: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let sign {
                    SignView(sign: sign, size: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                }
                Text(words)
                    .written(WindowType.text, Bauspiel.Palette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Button(verb, action: act).buttonStyle(.pill)
                if let dismiss {
                    Button(dismiss.title, action: dismiss.act).buttonStyle(.pill(.quiet))
                }
            }
        }
        .frame(maxWidth: HomeFaces.widest)
        .padding(.top, 20)
    }
}

/// What the start of the app found, or what went wrong while the window was closed or behind another
/// app. It stays until somebody has read it.
private struct UnreadLine: View {
    var state: AppState
    let unread: WindowNotices.Item

    var body: some View {
        QuietLine(
            words: unread.notice.message, sign: unread.notice.kind == .info ? nil : .need, verb: L10n.tr("Done")
        ) { state.putAway(unread) }
    }
}

/// What would make Ramble better for this person, with the one button for it. The window of the
/// dictation never says it. It goes with the next dictation.
struct OfferLine: View {
    var state: AppState
    let offer: VoiceOffer

    var body: some View {
        QuietLine(
            words: offer.message,
            verb: offer.actionTitle,
            dismiss: offer.dismissTitle.map { ($0, { state.dismissVoiceOffer(offer.kind) }) }
        ) { state.openVoiceOffer(offer.kind) }
            // Home can stand behind the app that somebody dictates into, and there nobody has read it.
            .onAppear { if NSApp.isActive { state.homeOfferWasSeen() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                state.homeOfferWasSeen()
            }
    }
}

/// The words while they are being said, the newest in ink. Until the first one
/// comes, and where Ramble is not to show them, the line before stays.
private struct WordsAsTheyCome: View {
    var state: AppState
    @ObservedObject var take: OverlayModel
    @Binding var hasWords: Bool
    @State private var tail = LiveTail()

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !tail.isEmpty {
                LastLines {
                    words
                    Text(verbatim: "–\n–\n–\n–").hidden()
                    // That something left at the top needs no sign here.
                    Color.clear.frame(width: 0, height: 0)
                }
                .written(WindowType.words)
                .clipped()
                .environment(\.layoutDirection, tail.fresh.runsRightToLeft ? .rightToLeft : .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 28)
            }
        }
        .onChange(of: take.livePreview, initial: true) { _, words in
            if let words, !state.coverHistoryText {
                tail = LiveTail(words)
            } else if state.dictationState == .preparing || state.dictationState == .listening {
                // Taken away while the person speaks: a password field has the
                // caret, or the words are covered. After the key is up they
                // stay until they have landed.
                tail = LiveTail()
            }
            hasWords = !tail.isEmpty
        }
    }

    private var words: Text {
        let quiet: Text = Text(verbatim: tail.quiet).foregroundStyle(Bauspiel.Palette.secondary)
        let fresh: Text = Text(verbatim: tail.fresh).foregroundStyle(Bauspiel.Palette.ink)
        return quiet + fresh
    }
}

/// Whoever shows the dictation that runs, and so knows its words and how loud it
/// is. Both change too often to be kept by the state of the app.
@MainActor
protocol TakeShowing: AnyObject {
    var shownTake: OverlayModel { get }
}

private extension AppState {
    var shownTake: OverlayModel? { (overlay as? any TakeShowing)?.shownTake }
}
