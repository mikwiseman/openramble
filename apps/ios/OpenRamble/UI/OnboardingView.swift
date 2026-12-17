import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

private enum Page {
    static let margin: CGFloat = 20
}

/// Three-screen first run on iPhone and iPad (`HANDOFF.md` §8):
/// 1. Welcome: what Ramble is; "Get started" starts both downloads (speaker model first).
/// 2. Your voice: teaches Voice Lock (skippable with "Not now") while the speech model downloads.
/// 3. Try it: real dictation with inline download progress if waiting, Guide link, and "Done".
struct IOSOnboardingFlowView: View {
    let isReplay: Bool
    let onFinish: () -> Void

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(ModelSetup.self) private var setup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(IOSOnboardingStep.savedStepKey) private var savedStepRaw = -1

    @State private var step: IOSOnboardingStep
    @State private var movingForward = true
    @State private var pace = DownloadPace()
    @State private var initialTakeIDs: Set<Take.ID> = []
    @State private var trialTakeID: Take.ID?
    @State private var showsGuide = false

    init(initialStep: IOSOnboardingStep = .welcome, isReplay: Bool = false, onFinish: @escaping () -> Void) {
        self.isReplay = isReplay
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            Group {
                switch step {
                case .welcome: welcomeScreen
                case .yourVoice: yourVoiceScreen
                case .tryIt: tryItScreen
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(step)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
                    )
            )

            footer
        }
        .background(Bauspiel.Palette.page)
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in recording ? .start : .stop }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .onAppear {
            initialTakeIDs = Set(store.takes.map(\.id))
            if !isReplay { savedStepRaw = step.rawValue }
        }
        .onChange(of: step) { _, newStep in
            if !isReplay { savedStepRaw = newStep.rawValue }
        }
        .onChange(of: store.takes.map(\.id)) { _, ids in
            if let newest = ids.last(where: { !initialTakeIDs.contains($0) }) {
                trialTakeID = newest
            }
        }
        .onChange(of: setup.phase, initial: true) { _, phase in
            if case let .downloading(received, _) = phase {
                pace.note(received: received, at: Date.now.timeIntervalSinceReferenceDate)
            } else {
                pace = DownloadPace()
            }
        }
        .sheet(isPresented: $showsGuide) {
            IOSFeatureGuideSheet()
        }
    }

    private var modelProgress: IOSModelProgress {
        switch setup.phase {
        case .absent: return .absent
        case .downloading: return .downloading
        case .checking, .verifying, .removing: return .verifying
        case .failed: return .failed
        case .ready: return .ready
        }
    }

    private var trialTake: Take? {
        guard let trialTakeID else { return nil }
        return store.take(trialTakeID)
    }

    // MARK: - Top bar

    private var topBar: some View {
        ZStack {
            if step != .welcome {
                Text(step.progressText)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .accessibilityLabel(step.progressAccessibilityLabel)
            }

            HStack {
                if step.hasPrevious {
                    Button {
                        back()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.body.weight(.medium))
                            Text("Back")
                        }
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    }
                    .buttonStyle(.plain)
                    .disabled(dictation.isRecording)
                }

                Spacer(minLength: 12)

                if step == .welcome {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Image(systemName: "globe")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .frame(width: 40, height: 40)
                            .background(Bauspiel.Palette.soft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("App language")
                } else if step == .yourVoice {
                    Button("Not now") {
                        dictation.resetVoiceLockTeachingUI()
                        forward()
                    }
                    .typeset(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, Page.margin)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(minHeight: 44)
    }

    // MARK: - Screen 1: Welcome

    private var welcomeScreen: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 16)

                IOSWelcomeWaveformPicture()
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Think out loud in a loud room.")
                        .typeset(Bauspiel.Typography.display)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text("Ramble types what you say and leaves out everyone else. Your voice never leaves this \(DeviceName.current).")
                        .typeset(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 520, alignment: .leading)

                Spacer(minLength: 12)
            }
            .padding(.horizontal, Page.margin)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Screen 2: Your voice

    private var yourVoiceScreen: some View {
        VoiceLockTeachingView(
            fresh: false,
            embeddedInOnboarding: true,
            onSkip: { forward() },
            onCompleted: { forward() }
        )
    }

    // MARK: - Screen 3: Try it

    private var tryItScreen: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Text("Try it.")
                        .typeset(Bauspiel.Typography.display)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("Tap the dot and talk. Tap it again when you are done.")
                        .typeset(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 12)

                if !setup.isReady {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(Bauspiel.Palette.ink)
                        Text("Almost ready")
                            .typeset(Bauspiel.Typography.heading)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        if case let .downloading(received, total) = setup.phase, total > 0 {
                            ProgressView(value: Double(received), total: Double(total))
                                .tint(Bauspiel.Palette.ink)
                                .frame(maxWidth: 260)
                        } else if case let .failed(message, _) = setup.phase {
                            Text(message)
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .multilineTextAlignment(.center)
                            Button("Try again") { setup.download() }
                                .buttonStyle(.soft)
                        }
                    }
                    .padding(.vertical, 28)
                } else {
                    VStack(spacing: 18) {
                        if let live = dictation.live, dictation.isRecording {
                            let text = live.settled + live.tentative
                            if !text.isEmpty {
                                Text(LivePage.words(settled: live.settled, tentative: live.tentative))
                                    .typeset(Bauspiel.Typography.words)
                                    .frame(maxWidth: 520, alignment: .leading)
                                    .inItsOwnDirection(text)
                                    .padding(16)
                                    .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(Bauspiel.Palette.divider, lineWidth: 1)
                                    )
                            }
                        } else if let take = trialTake, take.hasWords {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(take.text)
                                    .typeset(Bauspiel.Typography.words)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .inItsOwnDirection(take.text)
                                HStack(spacing: 6) {
                                    SignView(sign: .done, size: 14)
                                    Text("Done")
                                        .typeset(Bauspiel.Typography.meta)
                                        .foregroundStyle(Bauspiel.Palette.grey)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: 520, alignment: .leading)
                            .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Bauspiel.Palette.divider, lineWidth: 1)
                            )
                        }

                        RecordBlock(recording: dictation.isRecording) {
                            Task { await dictation.toggle() }
                        }
                    }
                    .padding(.vertical, 12)
                }

                Button("See everything Ramble can do") {
                    showsGuide = true
                }
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(.horizontal, Page.margin)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if let dl = downloadFooterLine {
                HStack(spacing: 8) {
                    Text(dl.text)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(dl.isError ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if dl.isError {
                        Button("Try again") { setup.download() }
                            .buttonStyle(.soft)
                    }
                }
            }

            if step == .welcome {
                Button {
                    if step.downloadsOnContinue(model: modelProgress) {
                        setup.download()
                    }
                    forward()
                } label: {
                    Text("Get started")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.ink)
                .frame(maxWidth: 520)

                if let note = step.costNote(
                    model: modelProgress,
                    downloadSize: DownloadPace.size(setup.totalDownloadByteCount)
                ) {
                    Text(note)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                }
            } else if step == .tryIt {
                Button {
                    finish()
                } label: {
                    Text("Done")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.ink)
                .disabled(dictation.isRecording)
                .frame(maxWidth: 520)
            }

            // Three step dots
            HStack(spacing: 6) {
                ForEach(IOSOnboardingStep.allCases, id: \.self) { candidate in
                    Capsule()
                        .fill(candidate == step ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                        .frame(width: candidate == step ? 20 : 6, height: 6)
                }
            }
            .accessibilityHidden(true)
            .padding(.top, 2)
        }
        .padding(.horizontal, Page.margin)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var downloadFooterLine: (text: String, isError: Bool)? {
        switch setup.phase {
        case let .downloading(received, total):
            let pct = total > 0 ? Int((Double(received) / Double(total) * 100).rounded()) : 0
            return (String(localized: "Downloading the speech model · \(pct)%"), false)
        case .verifying:
            return (String(localized: "Checking the download"), false)
        case let .failed(message, _):
            return (message, true)
        case .ready:
            guard step != .welcome else { return nil }
            return (String(localized: "Speech model ready"), false)
        case .absent, .checking, .removing:
            return nil
        }
    }

    // MARK: - Navigation

    private func forward() {
        guard let next = step.next else { return }
        movingForward = true
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) {
            step = next
        }
    }

    private func back() {
        guard !dictation.isRecording, let previous = step.previous else { return }
        if step == .yourVoice { dictation.resetVoiceLockTeachingUI() }
        movingForward = false
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) {
            step = previous
        }
    }

    private func finish() {
        guard !dictation.isRecording else { return }
        dictation.resetVoiceLockTeachingUI()
        savedStepRaw = -1
        onFinish()
    }
}

/// Centered level-bar picture on Screen 1 ("around you" · "you" · "around you").
private struct IOSWelcomeWaveformPicture: View {
    private static let heights: [(CGFloat, Bool)] = [
        (14, false), (22, false), (12, false), (26, false), (16, false),
        (10, false), (20, false), (14, false), (24, false), (16, false),
        (36, true), (56, true), (42, true), (26, true), (66, true), (50, true), (22, true), (60, true), (44, true),
        (16, false), (24, false), (14, false), (20, false), (12, false),
        (26, false), (16, false), (22, false), (12, false), (16, false),
    ]

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RadialGradient(
                    colors: [Bauspiel.Palette.live.opacity(0.14), .clear],
                    center: .center,
                    startRadius: 8,
                    endRadius: 96
                )
                .frame(width: 220, height: 88)

                HStack(spacing: 4) {
                    ForEach(Array(Self.heights.enumerated()), id: \.offset) { _, bar in
                        Capsule()
                            .fill(bar.1 ? Bauspiel.Palette.live : Bauspiel.Palette.soft3)
                            .frame(width: 3, height: bar.0)
                    }
                }
            }

            HStack {
                Text("around you")
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                Spacer()
                Text("you")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.live)
                Spacer()
                Text("around you")
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            .frame(maxWidth: 280)
        }
    }
}

/// Chapters of the iPhone and iPad feature guide, with Noisy rooms first (`COPY.md` A11).
enum IOSFeatureGuideTopic: String, CaseIterable, Identifiable, Sendable {
    case noisyRooms
    case dictation
    case everywhere
    case playbackAndNotes
    case rewriteAndMac
    case privacy

    var id: Self { self }

    var title: String {
        switch self {
        case .noisyRooms: return String(localized: "Noisy rooms")
        case .dictation: return String(localized: "Dictation")
        case .everywhere: return String(localized: "Any app")
        case .playbackAndNotes: return String(localized: "Voice notes")
        case .rewriteAndMac: return String(localized: "Reword and Mac")
        case .privacy: return String(localized: "Privacy")
        }
    }
}

/// The guide on its own, opened from Screen 3 and from Settings.
struct IOSFeatureGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTopic: IOSFeatureGuideTopic = .noisyRooms

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("How Ramble works on this \(DeviceName.current).")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .padding(.horizontal, Page.margin)

                    IOSFeatureGuideContent(selectedTopic: $selectedTopic)
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Bauspiel.Palette.page)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("How Ramble works")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", image: "ic-check") }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.large])
    }
}

/// The feature guide, by topic.
struct IOSFeatureGuideContent: View {
    @Binding var selectedTopic: IOSFeatureGuideTopic
    @State private var showCleaned = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ScrollView(.horizontal) {
                Switcher(
                    options: IOSFeatureGuideTopic.allCases.map { ($0, $0.title) },
                    selection: $selectedTopic,
                    label: "Topic"
                )
                .fixedSize()
                .padding(.horizontal, Page.margin)
            }
            .scrollIndicators(.hidden)

            VStack(alignment: .leading, spacing: 32) {
                switch selectedTopic {
                case .noisyRooms: noisyRoomsCards
                case .dictation: dictationCards
                case .everywhere: everywhereCards
                case .playbackAndNotes: playbackAndNotesCards
                case .rewriteAndMac: rewriteAndMacCards
                case .privacy: privacyCards
                }
            }
            .padding(.horizontal, Page.margin)
            .id(selectedTopic)
            .transition(.opacity)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: selectedTopic)
        }
    }

    // MARK: - Topic 0: Noisy rooms (A11)

    private var noisyRoomsCards: some View {
        IOSGuideCard(title: "Noisy rooms") {
            IOSGuideRow(
                title: "Voice Lock",
                detail: "Ramble learns your voice in about 15 seconds. After that it writes what you say and leaves out people talking near you."
            )
            IOSGuideRow(
                title: "One profile per microphone",
                detail: "Teach each microphone you use. Ramble tells you when it has not heard you on one yet."
            )
            IOSGuideRow(
                title: "You are told",
                detail: "When a voice is left out, a short note says so. If Ramble gets it wrong, “Show it anyway” brings the words back."
            )
        }
    }

    // MARK: - Topic 1: Dictation

    private var dictationCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Live words") {
                IOSGuideRow(
                    title: "Words appear while you speak",
                    detail: "Press the record button and talk. Confirmed words appear as you speak, and long recordings write piece by piece."
                )
                IOSGuideRow(
                    title: "Keeps listening when locked",
                    detail: "Ramble keeps listening when you lock the screen or switch apps."
                )
                IOSGuideRow(
                    title: "25 European languages detected automatically",
                    detail: "Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, or 17 more, one language per dictation, without changing a setting."
                )
            }

            IOSGuideCard(title: "Clean-up") {
                Text("When you speak English or Russian, rule-based clean-up drops hesitations, stutters, and spoken corrections while keeping your own wording.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)

                Switcher(
                    options: [(false, String(localized: "Said")), (true, String(localized: "Written"))],
                    selection: $showCleaned,
                    label: "Comparison"
                )

                VStack(alignment: .leading, spacing: 4) {
                    iosExampleBox(
                        label: "Correction",
                        raw: String(localized: "Um, let’s meet Tuesday, scratch that, let’s meet Wednesday."),
                        cleaned: String(localized: "Let’s meet Wednesday.")
                    )
                    iosExampleBox(
                        label: "Email address",
                        raw: String(localized: "Send it to john dot smith at example dot com."),
                        cleaned: String(localized: "Send it to john.smith@example.com.")
                    )
                    iosExampleBox(
                        label: "Russian fillers",
                        raw: "Мы, э, думаем, что, ээ, надо подождать.",
                        cleaned: "Мы думаем, что надо подождать."
                    )
                }
            }

            IOSGuideCard(title: "Spoken commands") {
                IOSGuideRow(
                    title: "“Scratch that” or “отмени последнее”",
                    detail: "Removes the phrase or sentence you said right before it."
                )
                IOSGuideRow(
                    title: "“New paragraph” and “new line”",
                    detail: "Starts a new paragraph or adds a line break. Also works in Russian as “новый абзац” and “новая строка”."
                )
                IOSGuideRow(
                    title: "“Bullet point” or “новый пункт”",
                    detail: "Formats spoken items into a clean bulleted list."
                )
            }
        }
    }

    private func iosExampleBox(label: LocalizedStringKey, raw: String, cleaned: String) -> some View {
        let words = showCleaned ? cleaned : raw
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
            Text(words)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(showCleaned ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(words)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }

    // MARK: - Topic 2: Any App

    private var everywhereCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSKeyboardSetupCard()
            IOSQuickTriggersCard()
        }
    }

    // MARK: - Topic 3: Voice Notes and Playback

    private var playbackAndNotesCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Playback") {
                IOSGuideRow(
                    title: "Tap any word to hear it",
                    detail: "Every dictation keeps its audio. Open a dictation and tap any word to jump playback straight to that moment."
                )
                IOSGuideRow(
                    title: "Search History and Spotlight",
                    detail: "Press search beside the record control to find any word you said. In Settings, you can also show your dictations in Spotlight."
                )
            }

            IOSGuideCard(title: "Voice messages") {
                IOSGuideRow(
                    title: "Share from Telegram, WhatsApp, or Files",
                    detail: "Share any audio or video message to Ramble from another app’s Share sheet, or press more and choose Add audio or video."
                )
                IOSGuideRow(
                    title: "Identify speakers",
                    detail: "A small model, downloaded with the speech model, tells voices apart in recordings with several people."
                )
            }
        }
    }

    // MARK: - Topic 4: Rewrite, Snippets, and Mac

    private var rewriteAndMacCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "Reword") {
                IOSGuideRow(
                    title: "Reword or summarize any dictation",
                    detail: "On iOS 26 with Apple Intelligence, open a dictation and choose Reword to clean up, turn into bullet points, draft a short email, translate, or summarize into decisions and action items."
                )
                IOSGuideRow(
                    title: "Restore with one tap",
                    detail: "Rewording runs strictly on this \(DeviceName.current) with zero cloud requests, and you can restore your original spoken words with one tap."
                )
            }

            IOSGuideCard(title: "Dictionary and Mac") {
                IOSGuideRow(
                    title: "Words and voice snippets",
                    detail: "Add names and snippets in Settings, under Dictionary. Bring them over from your Mac with a QR code, AirDrop or Handoff."
                )
                IOSGuideRow(
                    title: "Continue a dictation on your Mac",
                    detail: "When you view a dictation on this \(DeviceName.current), local Apple Continuity Handoff lets you open it on your Mac over Bluetooth and peer-to-peer Wi-Fi with no cloud storage."
                )
            }
        }
    }

    // MARK: - Topic 5: Privacy

    private var privacyCards: some View {
        IOSGuideCard(title: "Zero cloud") {
            IOSGuideRow(
                title: "Everything stays on this \(DeviceName.current)",
                detail: "Speech recognition, speaker labels, snippets, and rewording run on this \(DeviceName.current). There is no account, no analytics, and no telemetry."
            )
            IOSGuideRow(
                title: "Local-only clipboard",
                detail: "When Copy each dictation is on, copied words stay on this \(DeviceName.current) only and are never sent to Universal Clipboard on other devices."
            )
            IOSGuideRow(
                title: "Excluded from iCloud Backup",
                detail: "Your dictations, audio, words, and models are kept out of iCloud Backup and are removed when you delete them or uninstall the app."
            )
        }
    }
}

/// How to turn on the keyboard, and why it asks for Full Access.
struct IOSKeyboardSetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("The keyboard")
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text("Dictate and insert voice snippets inside Messages, Telegram, WhatsApp, Mail, Safari, and Notes.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                numberedStep(1, "Open Settings on this \(DeviceName.current).")
                numberedStep(2, "Tap General, then Keyboard, then Keyboards.")
                numberedStep(3, "Tap Add New Keyboard and pick Ramble.")
                numberedStep(4, "Open Ramble in the list and turn on Allow Full Access.")
            }

            Text("Full Access lets the keyboard reach the speech model on this \(DeviceName.current). Nothing is sent anywhere.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func numberedStep(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 24, height: 24)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Action button, Control Center, Dynamic Island, and Siri.
private struct IOSQuickTriggersCard: View {
    var body: some View {
        IOSGuideCard(title: "From anywhere") {
            IOSGuideRow(
                title: "Action button",
                detail: "Open iOS Settings, tap Action Button, choose Controls, and pick Dictate to start recording with one press."
            )
            IOSGuideRow(
                title: "Control Center and Lock Screen",
                detail: "Add the Ramble control to Control Center or your Lock Screen to start and stop dictations without unlocking."
            )
            IOSGuideRow(
                title: "Dynamic Island and Lock Screen privacy",
                detail: "Live Activities show recording status and word count only. Your spoken words never appear on the Lock Screen."
            )
            IOSGuideRow(
                title: "Siri and Shortcuts",
                detail: "Use Siri to start dictation, or build a Shortcut that turns any audio file into text offline."
            )
        }
    }
}

private struct IOSGuideCard<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IOSGuideRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .typeset(Bauspiel.Typography.label)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
