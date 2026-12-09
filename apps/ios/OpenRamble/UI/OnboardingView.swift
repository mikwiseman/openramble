import DictationCore
import SwiftUI
import UIKit

/// Steps of the post-download iPhone walkthrough.
enum IOSOnboardingStep: Int, CaseIterable, Sendable {
    case tryIt
    case everywhere
    case guide

    var next: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue + 1) }
    var previous: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue - 1) }
    var hasPrevious: Bool { previous != nil }
    var isLast: Bool { next == nil }

    /// A label on a block, so lowercase and short.
    var primaryButtonTitle: String {
        isLast ? String(localized: "start") : String(localized: "continue")
    }

    var progressAccessibilityLabel: String {
        let number = (rawValue + 1).formatted(), count = Self.allCases.count.formatted()
        return String(localized: "Step \(number) of \(count)")
    }
}

/// Pure policy deciding when the iPhone walkthrough runs automatically.
enum IOSOnboardingPolicy {
    /// Only new installs with no takes yet see the automatic walkthrough after
    /// the voice model downloads. Existing users updating the app go straight
    /// to their takes.
    static func shouldShowWalkthrough(completed: Bool, existingTakeCount: Int) -> Bool {
        !completed && existingTakeCount == 0
    }
}

/// Interactive practice phrases on the iPhone try-out step.
enum IOSTryOutPrompt: String, CaseIterable, Identifiable, Sendable {
    case cleanUp
    case bulletList

    var id: Self { self }

    var title: String {
        switch self {
        case .cleanUp: return String(localized: "clean up")
        case .bulletList: return String(localized: "bullet list")
        }
    }

    /// What to say: in the language whose spoken commands it shows.
    var phrase: String {
        switch self {
        case .cleanUp:
            return String(localized: "“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”")
        case .bulletList:
            return String(localized: "“Plan for tomorrow. Bullet point call Alex. Bullet point send the slides.”")
        }
    }

    var note: String {
        switch self {
        case .cleanUp:
            return String(localized: "When you speak English or Russian, Clean Verbatim removes filler words and anything you cancel with “scratch that”, without rewriting your phrasing.")
        case .bulletList:
            return String(localized: "Say “bullet point” or “new bullet” to format spoken items as a list automatically.")
        }
    }
}

/// Chapters of the iPhone feature guide, shared between onboarding and Settings.
enum IOSFeatureGuideTopic: String, CaseIterable, Identifiable, Sendable {
    case dictation
    case everywhere
    case playbackAndNotes
    case rewriteAndMac
    case privacy

    var id: Self { self }

    var title: String {
        switch self {
        case .dictation: return String(localized: "dictation")
        case .everywhere: return String(localized: "any app")
        case .playbackAndNotes: return String(localized: "voice notes")
        case .rewriteAndMac: return String(localized: "rewrite and Mac")
        case .privacy: return String(localized: "privacy")
        }
    }
}

private enum Page {
    static let margin: CGFloat = 20
}

/// Three-step walkthrough shown once after the voice model is ready.
struct IOSOnboardingFlowView: View {
    let onFinish: () -> Void

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: IOSOnboardingStep
    @State private var movingForward = true
    @State private var selectedPrompt: IOSTryOutPrompt = .cleanUp
    @State private var trialTakeID: Take.ID?
    @State private var guideTopic: IOSFeatureGuideTopic = .dictation
    @State private var initialTakeIDs: Set<Take.ID> = []

    init(initialStep: IOSOnboardingStep = .tryIt, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Back, three steps as blocks, skip.
            ZStack {
                HStack(spacing: 4) {
                    ForEach(IOSOnboardingStep.allCases, id: \.self) { candidate in
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(candidate == step ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                            .frame(width: candidate == step ? 16 : 8, height: 8)
                    }
                }
                .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: step)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(step.progressAccessibilityLabel)

                HStack {
                    if step.hasPrevious {
                        Button("back") { back() }
                            .buttonStyle(.quiet)
                            .disabled(dictation.isRecording)
                    }
                    Spacer()
                    if !step.isLast {
                        Button("skip") { finish() }
                            .buttonStyle(.quiet)
                            .disabled(dictation.isRecording)
                    }
                }
            }
            .padding(.horizontal, Page.margin - Bauspiel.Size.quietPadding)
            .padding(.top, 8)

            stepContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(step)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
                        )
                )

            Button(step.primaryButtonTitle) {
                if step.isLast {
                    finish()
                } else {
                    forward()
                }
            }
            .buttonStyle(.inkWide)
            .disabled(dictation.isRecording)
            .padding(.horizontal, Page.margin)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .background(Bauspiel.Palette.page)
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in
            recording ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .onAppear {
            initialTakeIDs = Set(store.takes.map(\.id))
        }
        .onChange(of: store.takes.map(\.id)) { _, ids in
            if let newest = ids.last(where: { !initialTakeIDs.contains($0) }) {
                trialTakeID = newest
            }
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .tryIt: tryItStep
        case .everywhere: everywhereStep
        case .guide: guideStep
        }
    }

    // MARK: - Step 1: Try it

    private var activeTrialTake: Take? {
        guard let id = trialTakeID else { return nil }
        return store.take(id)
    }

    private var tryItStep: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    GuideTitle(
                        title: "press and speak.",
                        note: "Words appear on this iPhone as you talk, and are copied when you stop."
                    )

                    Switcher(
                        options: IOSTryOutPrompt.allCases.map { ($0, $0.title) },
                        selection: $selectedPrompt,
                        label: "Try"
                    )
                    .disabled(dictation.isRecording)

                    VStack(alignment: .leading, spacing: 8) {
                        trialState
                        trialWords
                    }
                    .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)

                    Text(selectedPrompt.note)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Page.margin)
                .padding(.top, 24)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)

            VStack(spacing: 12) {
                if dictation.isRecording {
                    LiveSkyline(levels: dictation.levels)
                        .transition(.opacity)
                }
                RecordBlock(recording: dictation.isRecording) {
                    Task { await dictation.toggle() }
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: dictation.isRecording)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }

    /// What the try-out is doing, as a sign and a word.
    @ViewBuilder private var trialState: some View {
        HStack(spacing: 8) {
            if dictation.isRecording {
                SignView(sign: .listening, size: 16)
                stateWord("listening")
            } else if let take = activeTrialTake, take.state == .writing {
                WritingDots(dot: 4)
                stateWord(Text(WritingLine.label(for: dictation.progress[take.id])))
            } else if let take = activeTrialTake, take.hasWords {
                SignView(sign: .done, size: 16)
                stateWord("kept")
            } else {
                stateWord("try saying", grey: true)
            }
        }
        .frame(minHeight: 20)
        .accessibilityElement(children: .combine)
    }

    private func stateWord(_ word: LocalizedStringKey, grey: Bool = false) -> some View {
        stateWord(Text(word), grey: grey)
    }

    private func stateWord(_ word: Text, grey: Bool = false) -> some View {
        word
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(grey ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
    }

    @ViewBuilder private var trialWords: some View {
        let settled = dictation.live?.settled ?? ""
        let tentative = dictation.live?.tentative ?? ""
        if dictation.isRecording, !settled.isEmpty || !tentative.isEmpty {
            Text(LivePage.words(settled: settled, tentative: tentative))
                .typeset(Bauspiel.Typography.words)
                .inItsOwnDirection(settled + tentative)
        } else if !dictation.isRecording, let take = activeTrialTake, take.hasWords {
            Text(take.text)
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(take.text)
        } else if !dictation.isRecording, let take = activeTrialTake, take.state == .writing,
                  let draft = dictation.drafts[take.id], !draft.isEmpty {
            Text(draft)
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(draft)
        } else {
            Text(selectedPrompt.phrase)
                .typeset(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .inItsOwnDirection(selectedPrompt.phrase)
        }
    }

    // MARK: - Step 2: Any app

    private var everywhereStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                GuideTitle(
                    title: "in any app.",
                    note: "Turn on the dictation keyboard, or start a take from your Lock Screen and the Action button."
                )
                IOSKeyboardSetupCard()
                IOSQuickTriggersCard()
            }
            .padding(.horizontal, Page.margin)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Step 3: What it does

    private var guideStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GuideTitle(
                    title: "what it does.",
                    note: "You can open this again from the more button, under How It Works."
                )
                .padding(.horizontal, Page.margin)

                IOSFeatureGuideContent(selectedTopic: $guideTopic)
            }
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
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
        guard let previous = step.previous else { return }
        movingForward = false
        withAnimation(reduceMotion ? nil : Bauspiel.Motion.slide) {
            step = previous
        }
    }

    private func finish() {
        guard !dictation.isRecording else { return }
        onFinish()
    }
}

/// A walkthrough page's title in the label face, and one line under it.
private struct GuideTitle: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(note)
                .typeset(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The guide on its own, opened from the more button and from Settings.
struct IOSFeatureGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTopic: IOSFeatureGuideTopic = .dictation

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("How each feature works on this iPhone, offline.")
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
                    Text("how it works")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.large])
    }
}

/// The feature guide, by topic, for the walkthrough and the sheet.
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

    // MARK: - Topic 1: Dictation

    private var dictationCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "live words") {
                IOSGuideRow(
                    title: "Words appear while you speak",
                    detail: "Press the red block and talk. Settled words turn dark as you go, and long recordings write piece by piece."
                )
                IOSGuideRow(
                    title: "Keeps listening when locked",
                    detail: "Recognition runs on the iPhone processor with OpenRamble’s own engine, so you can lock the screen or switch apps while recording."
                )
                IOSGuideRow(
                    title: "25 European languages detected automatically",
                    detail: "Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, or 17 more, one language per take, without changing a setting."
                )
            }

            IOSGuideCard(title: "Clean Verbatim") {
                Text("When you speak English or Russian, rule-based cleanup drops hesitations, stutters, and spoken corrections while keeping your own wording.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)

                Switcher(
                    options: [(false, String(localized: "said")), (true, String(localized: "written"))],
                    selection: $showCleaned,
                    label: "Comparison"
                )

                VStack(alignment: .leading, spacing: 4) {
                    iosExampleBox(
                        label: "correction",
                        raw: String(localized: "Um, let's meet Tuesday, scratch that, let's meet Wednesday."),
                        cleaned: String(localized: "Let's meet Wednesday.")
                    )
                    iosExampleBox(
                        label: "email address",
                        raw: String(localized: "Send it to john dot smith at example dot com."),
                        cleaned: String(localized: "Send it to john.smith@example.com.")
                    )
                    // Russian in every language: it shows Russian being cleaned.
                    iosExampleBox(
                        label: "Russian fillers",
                        raw: "Мы, э, думаем, что, ээ, надо подождать.",
                        cleaned: "Мы думаем, что надо подождать."
                    )
                }
            }

            IOSGuideCard(title: "spoken commands") {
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

    /// The label belongs to the interface; the example is something said, so
    /// it reads in its own language's direction.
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
            IOSGuideCard(title: "playback") {
                IOSGuideRow(
                    title: "Tap any word to hear it",
                    detail: "Every take keeps its recording. Open a take and tap any word to jump playback straight to that moment."
                )
                IOSGuideRow(
                    title: "Search your history and Spotlight",
                    detail: "Press search beside the red block to find any word you said. In Settings, you can also show your takes in Spotlight."
                )
            }

            IOSGuideCard(title: "voice messages") {
                IOSGuideRow(
                    title: "Share from Telegram, WhatsApp, or Files",
                    detail: "Share any audio or video message to OpenRamble from another app’s Share sheet, or press more and choose Open Audio File."
                )
                IOSGuideRow(
                    title: "Offline speaker identification",
                    detail: "The 14 MB speaker model bundled with OpenRamble Voice separates different voices in multi-person recordings and voice notes on this iPhone."
                )
            }
        }
    }

    // MARK: - Topic 4: Rewrite, Snippets, and Mac

    private var rewriteAndMacCards: some View {
        VStack(alignment: .leading, spacing: 32) {
            IOSGuideCard(title: "rewrite") {
                IOSGuideRow(
                    title: "Rewrite or summarize any take",
                    detail: "On iOS 26 with Apple Intelligence, open a take and choose Rewrite to clean up, turn into bullet points, draft a short email, translate, or summarize into decisions and action items."
                )
                IOSGuideRow(
                    title: "Restore with one tap",
                    detail: "Rewrites run strictly on this iPhone with zero cloud requests, and you can restore your original spoken words with one tap."
                )
            }

            IOSGuideCard(title: "words and Mac") {
                IOSGuideRow(
                    title: "Words and voice snippets",
                    detail: "Teach custom names and spoken triggers in Settings, under Your Words. Sync them from your Mac offline with a QR code, an AirDrop file, or Continuity Handoff, or let the OpenRamble plugin in Antigravity, Claude, or Codex learn your names from your projects and show a QR code to scan."
                )
                IOSGuideRow(
                    title: "Continue a take on your Mac",
                    detail: "When you view a take on iPhone, local Apple Continuity Handoff lets you open it on your Mac over Bluetooth and peer-to-peer Wi-Fi with no cloud storage."
                )
            }
        }
    }

    // MARK: - Topic 5: Privacy

    private var privacyCards: some View {
        IOSGuideCard(title: "zero cloud") {
            IOSGuideRow(
                title: "Everything stays on this iPhone",
                detail: "Speech recognition, speaker labels, snippets, and rewrites run on this iPhone. There is no account, no analytics, and no telemetry."
            )
            IOSGuideRow(
                title: "Local-only clipboard",
                detail: "When Copy Each Take is on, copied words stay on this iPhone only and are never sent to Universal Clipboard on other devices."
            )
            IOSGuideRow(
                title: "Excluded from iCloud Backup",
                detail: "Your takes, recordings, words, and models are kept out of iCloud Backup and are removed when you delete them or uninstall the app."
            )
        }
    }
}

/// How to turn on the keyboard, and why it asks for Full Access.
private struct IOSKeyboardSetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("the keyboard")
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text("Dictate and insert voice snippets inside Messages, Telegram, WhatsApp, Mail, Safari, and Notes.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                numberedStep(1, "Open Settings on this iPhone.")
                numberedStep(2, "Tap General, then Keyboard, then Keyboards.")
                numberedStep(3, "Tap Add New Keyboard and pick OpenRamble.")
                numberedStep(4, "Open OpenRamble in the list and turn on Allow Full Access.")
            }

            Text("iOS requires Allow Full Access so the keyboard can hand off audio to the OpenRamble app on this iPhone. The keyboard has no network code.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            Button("open settings") {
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
        IOSGuideCard(title: "from anywhere") {
            IOSGuideRow(
                title: "Action button",
                detail: "Open iOS Settings, tap Action Button, choose Controls, and pick Dictate to start recording with one press."
            )
            IOSGuideRow(
                title: "Control Center and Lock Screen",
                detail: "Add the OpenRamble control to Control Center or your Lock Screen to start and stop takes without unlocking."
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

/// A group of the guide: a short label as its heading, then its rows with
/// air between them. No card, no dividers.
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
