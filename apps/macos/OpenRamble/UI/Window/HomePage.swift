import DictationCore
import SwiftUI

/// What Ramble does in one sentence, the two things that are the person's own choice,
/// and how much was said so far. While the person speaks the words come under the sentence.
struct HomePage: View {
    var state: AppState
    let window: WindowModel
    @State private var microphones = Microphones()
    @State private var need: HomeNeed?
    /// How much room the words take while nobody speaks, once that is known.
    @State private var words: CGSize?
    /// How tall what stands over the two pictures is.
    @State private var above: CGFloat?
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let isTaking = state.dictationState != .idle
        GeometryReader { place in
            let sheet = place.size.height
            let showsWhatsNew = WhatsNew.cardVisible(
                isOffered: state.offersWhatsNew,
                isTaking: isTaking,
                isRecording: state.meetingState != .idle,
                needsHelp: need != nil
            )
            let hasCard = need != nil || showsWhatsNew
            // A question is read to its end, and its buttons are seen: in a low window
            // the numbers wait for the answer.
            let asks = window.asksAboutLips || state.has(.lips) && state.lipsHelp.needsTheClick
            let showsNumbers = !asks || isTaking
                || HomeLayout.hasRoom(for: words?.height ?? 0, in: sheet)
            PageWithFoot(foot: showsNumbers ? HomeLayout.foot(lift: shape.lift) : max(24, shape.lift)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            HomeSentence(state: state)
                            UnderSentence(state: state, microphones: microphones, isTaking: isTaking)
                            if !isTaking { WhispersGetBetter(state: state) }
                            if showsWhatsNew {
                                WhatsNewCard(state: state, window: window)
                                    .padding(.top, 24)
                                    .transition(.opacity)
                            }
                            if let need, !isTaking {
                                NeedCard(state: state, need: need)
                                    .padding(.top, 24)
                                    .transition(.opacity)
                            }
                        }
                        .onGeometryChange(for: CGFloat?.self) { isTaking ? nil : $0.size.height } action: { new in
                            guard let new, new != above else { return }
                            // The page opens with it. After that a card came or went.
                            var how = Transaction()
                            how.disablesAnimations = above == nil
                            withTransaction(how) { above = new }
                        }
                        if !isTaking {
                            HomeFacesView(
                                state: state, window: window, sheet: place.size, hasCard: hasCard,
                                above: above.map { $0 + shape.top }
                            )
                            .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, shape.side)
                    .padding(.top, shape.top)
                    .padding(.bottom, HomeLayout.end)
                    // Measured again when the person is done: the card may have
                    // gone meanwhile.
                    .onGeometryChange(for: CGSize?.self) { isTaking ? nil : $0.size } action: { new in
                        guard let new, new != words else { return }
                        // At the same width a card came or went. At another one the
                        // page opens, or the window is drawn wider, and the page keeps
                        // up at once.
                        withAnimation(still || new.width != words?.width ? nil : Bauspiel.Motion.move) { words = new }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .bottom) { SheetFade(edge: .bottom) }
            } bottom: {
                ZStack(alignment: .bottom) {
                    if showsNumbers {
                        HomeFoot(state: state, window: window).transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(still ? nil : Bauspiel.Motion.move, value: showsNumbers)
            }
        }
        .animation(still ? nil : Bauspiel.Motion.move, value: isTaking)
        .animation(still ? nil : Bauspiel.Motion.move, value: need)
        .animation(still ? nil : Bauspiel.Motion.move, value: state.showsWhatsNewCard)
        .background { NeedWatch(state: state, need: $need) }
        .watches(microphones, of: state)
    }
}

// MARK: - Under the sentence

/// Only what has to be said: how a dictation ends, and a microphone that is missing or
/// silent. While the person speaks the words themselves come.
private struct UnderSentence: View {
    var state: AppState
    let microphones: Microphones
    let isTaking: Bool
    /// A dictation heard nothing, and why that may be.
    @State private var silence: String?
    /// The microphone stood low, and a click helps.
    @State private var isTooQuiet = false
    @State private var hasWords = false

    var body: some View {
        let showsWords = isTaking && hasWords
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 14) {
                if let problem = microphones.missing ?? silence {
                    UnderLine(words: problem, sign: .need)
                } else if let told = state.louderMicrophone, !isTaking {
                    UnderLine(words: told, sign: .done)
                } else if let line = whileTaking {
                    UnderLine(words: line)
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
            isTooQuiet = notice?.offersLouderMicrophone == true
            silence = isTooQuiet || notice?.reason == .silentInput ? notice?.message : nil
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
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 660, alignment: .leading)
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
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
                .frame(maxWidth: 760, alignment: .leading)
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
        let quiet: Text = Text(verbatim: tail.quiet).foregroundStyle(Bauspiel.Palette.caption)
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
