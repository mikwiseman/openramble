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

    var primaryButtonTitle: String {
        isLast ? "Start using OpenRamble" : "Continue"
    }

    var progressAccessibilityLabel: String {
        "Step \(rawValue + 1) of \(Self.allCases.count)"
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
        case .cleanUp: return "Clean up fillers"
        case .bulletList: return "Bullet list"
        }
    }

    var phrase: String {
        switch self {
        case .cleanUp:
            return "\"Let's meet Tuesday. Scratch that. Let's meet Wednesday.\""
        case .bulletList:
            return "\"Plan for tomorrow. Bullet point call Alex. Bullet point send the slides.\""
        }
    }

    var note: String {
        switch self {
        case .cleanUp:
            return "Clean Verbatim removes filler words and anything you cancel with \"scratch that\" without rewriting your phrasing."
        case .bulletList:
            return "Say \"bullet point\" or \"next bullet\" to format spoken items as a list automatically."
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
        case .dictation: return "Dictation"
        case .everywhere: return "Any app"
        case .playbackAndNotes: return "Voice notes"
        case .rewriteAndMac: return "Rewrite & Mac"
        case .privacy: return "Privacy"
        }
    }

    var symbol: String {
        switch self {
        case .dictation: return "waveform"
        case .everywhere: return "keyboard"
        case .playbackAndNotes: return "person.2"
        case .rewriteAndMac: return "wand.and.stars"
        case .privacy: return "lock.shield"
        }
    }
}

/// Three-step interactive walkthrough shown once after the voice model is ready.
struct IOSOnboardingFlowView: View {
    let onFinish: () -> Void

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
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
            // Top bar: centered progress pills and explicit Skip control.
            ZStack {
                HStack(spacing: 6) {
                    ForEach(IOSOnboardingStep.allCases, id: \.self) { candidate in
                        Capsule(style: .continuous)
                            .fill(candidate == step ? Color.primary : Color.secondary.opacity(0.28))
                            .frame(width: candidate == step ? 20 : 6, height: 6)
                    }
                }
                .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.15), value: step)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(step.progressAccessibilityLabel)

                HStack {
                    if step.hasPrevious {
                        Button("Back") { back() }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .disabled(dictation.isRecording)
                    }
                    Spacer()
                    if !step.isLast {
                        Button("Skip") { finish() }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .disabled(dictation.isRecording)
                    }
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 14)
            .padding(.bottom, 10)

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

            // Bottom action bar.
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                    .frame(height: GlassTokens.Stroke.hairline)
                    .accessibilityHidden(true)

                Button {
                    if step.isLast {
                        finish()
                    } else {
                        forward()
                    }
                } label: {
                    Text(step.primaryButtonTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .disabled(dictation.isRecording)
                .padding(.horizontal, Theme.margin)
                .padding(.top, 14)
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
        }
        .background(Color(.systemGroupedBackground))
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

    // MARK: - Step 1: Live Interactive Try-Out

    private var activeTrialTake: Take? {
        guard let id = trialTakeID else { return nil }
        return store.take(id)
    }

    private var tryItStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap, speak, and watch it write.")
                        .font(.system(size: 34, weight: .regular, design: .serif))
                        .tracking(-0.7)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text("Words appear on this iPhone as you talk and copy to your clipboard when you stop.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Scenario selector pills.
                HStack(spacing: 8) {
                    ForEach(IOSTryOutPrompt.allCases) { prompt in
                        Button {
                            selectedPrompt = prompt
                        } label: {
                            Text(prompt.title)
                                .font(.footnote.weight(selectedPrompt == prompt ? .semibold : .medium))
                                .foregroundStyle(selectedPrompt == prompt ? .primary : .secondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(
                                    selectedPrompt == prompt
                                        ? Theme.card(for: colorScheme)
                                        : Theme.recessed(for: colorScheme),
                                    in: Capsule(style: .continuous)
                                )
                                .overlay {
                                    if selectedPrompt == prompt {
                                        Capsule(style: .continuous)
                                            .strokeBorder(
                                                Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                                                lineWidth: 0.75
                                            )
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(dictation.isRecording)
                    }
                    Spacer()
                }

                // Live manuscript card.
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        if dictation.isRecording {
                            Label("Listening", systemImage: "record.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.recording)
                        } else if let take = activeTrialTake, take.state == .writing {
                            Label("Writing", systemImage: "waveform")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        } else if let take = activeTrialTake, take.hasWords {
                            Label("Copied to this iPhone", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.success)
                        } else {
                            Text("Try saying")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    if dictation.isRecording {
                        let settled = dictation.live?.settled ?? ""
                        let tentative = dictation.live?.tentative ?? ""
                        if !settled.isEmpty || !tentative.isEmpty {
                            Text(LivePage.words(settled: settled, tentative: tentative))
                                .font(Theme.words)
                                .lineSpacing(Theme.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(selectedPrompt.phrase)
                                .font(Theme.words)
                                .foregroundStyle(.tertiary)
                                .lineSpacing(Theme.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        VoiceView(levels: dictation.levels)
                            .frame(height: 36)
                    } else if let take = activeTrialTake, take.hasWords {
                        Text(take.text)
                            .font(Theme.words)
                            .lineSpacing(Theme.leading)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let take = activeTrialTake, take.state == .writing {
                        WritingLine(progress: dictation.progress[take.id])
                    } else {
                        Text(selectedPrompt.phrase)
                            .font(Theme.words)
                            .foregroundStyle(.tertiary)
                            .lineSpacing(Theme.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
                .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            trialCardStroke,
                            lineWidth: dictation.isRecording || (activeTrialTake?.hasWords ?? false) ? 1.25 : 0.75
                        )
                }

                Text(selectedPrompt.note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                // Tactile Liquid Glass record button right on the page.
                VStack(spacing: 10) {
                    Button {
                        Task { await dictation.toggle() }
                    } label: {
                        RecordMark(recording: dictation.isRecording)
                            .frame(width: Theme.recordSize, height: Theme.recordSize)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .disabled(dictation.phase == .starting)
                    .accessibilityLabel(dictation.isRecording ? "Stop" : "Record")
                    .accessibilityHint(dictation.isRecording ? "Stops recording and writes your words." : "Starts listening.")

                    Text(dictation.isRecording ? "Tap to stop" : "Tap to test your voice")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private var trialCardStroke: Color {
        if dictation.isRecording {
            return Theme.recording.opacity(0.45)
        }
        if activeTrialTake?.hasWords == true {
            return Theme.success.opacity(0.45)
        }
        return Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased)
    }

    // MARK: - Step 2: Dictate in Any App

    private var everywhereStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Use your voice in any app.")
                        .font(.system(size: 34, weight: .regular, design: .serif))
                        .tracking(-0.7)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text("Turn on the dictation keyboard or start a take from your Lock Screen and Action button.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                IOSKeyboardSetupCard()
                IOSQuickTriggersCard()
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Step 3: Complete Feature Guide

    private var guideStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Everything OpenRamble can do")
                        .font(.system(size: 32, weight: .regular, design: .serif))
                        .tracking(-0.6)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text("You can open this guide again anytime from Settings.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Theme.margin)

                IOSFeatureGuideContent(selectedTopic: $guideTopic)
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Navigation

    private func forward() {
        guard let next = step.next else { return }
        movingForward = true
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            step = next
        }
    }

    private func back() {
        guard let previous = step.previous else { return }
        movingForward = false
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            step = previous
        }
    }

    private func finish() {
        guard !dictation.isRecording else { return }
        onFinish()
    }
}

/// Standalone Feature Guide sheet opened from Setup, EmptyPage, or Settings.
struct IOSFeatureGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTopic: IOSFeatureGuideTopic = .dictation

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("How every feature works on this iPhone, completely offline.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.margin)

                    IOSFeatureGuideContent(selectedTopic: $selectedTopic)
                }
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Feature Guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// Reusable categorized feature guide for iPhone onboarding and Settings.
struct IOSFeatureGuideContent: View {
    @Binding var selectedTopic: IOSFeatureGuideTopic
    @State private var showCleaned = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(IOSFeatureGuideTopic.allCases) { topic in
                        Button {
                            selectedTopic = topic
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: topic.symbol)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(topic.title)
                                    .font(.subheadline.weight(selectedTopic == topic ? .semibold : .medium))
                            }
                            .foregroundStyle(selectedTopic == topic ? Color(.systemBackground) : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                selectedTopic == topic
                                    ? Color.primary
                                    : Theme.card(for: colorScheme),
                                in: Capsule(style: .continuous)
                            )
                            .overlay {
                                if selectedTopic != topic {
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                                            lineWidth: 0.75
                                        )
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedTopic == topic ? .isSelected : [])
                    }
                }
                .padding(.horizontal, Theme.margin)
            }
            .scrollIndicators(.hidden)

            VStack(alignment: .leading, spacing: 14) {
                switch selectedTopic {
                case .dictation: dictationCards
                case .everywhere: everywhereCards
                case .playbackAndNotes: playbackAndNotesCards
                case .rewriteAndMac: rewriteAndMacCards
                case .privacy: privacyCards
                }
            }
            .padding(.horizontal, Theme.margin)
            .id(selectedTopic)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selectedTopic)
        }
    }

    // MARK: - Topic 1: Dictation

    private var dictationCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSGuideCard(title: "Live words and background recording") {
                IOSGuideRow(
                    symbol: "waveform",
                    title: "Words appear while you speak",
                    detail: "Tap the red button and talk. Settled words turn dark as you go, and long recordings write piece by piece."
                )
                Divider()
                IOSGuideRow(
                    symbol: "lock.iphone",
                    title: "Keeps listening when locked",
                    detail: "Recognition runs on the iPhone processor with OpenRamble's own engine, so you can lock the screen or switch apps while recording."
                )
                Divider()
                IOSGuideRow(
                    symbol: "globe",
                    title: "25 European languages detected automatically",
                    detail: "Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, or 17 more languages one language per take without changing a setting."
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Clean Verbatim removes fillers without rewriting")
                    .font(.headline)
                Text("Rule-based cleanup drops hesitations, stutters, and spoken corrections while keeping your own wording.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker("Comparison", selection: $showCleaned) {
                    Text("You say").tag(false)
                    Text("OpenRamble writes").tag(true)
                }
                .pickerStyle(.segmented)

                iosExampleBox(
                    label: "Correction",
                    raw: "Um, let's meet Tuesday, scratch that, let's meet Wednesday.",
                    cleaned: "Let's meet Wednesday."
                )
                iosExampleBox(
                    label: "Email address",
                    raw: "Send it to john dot smith at example dot com.",
                    cleaned: "Send it to john.smith@example.com."
                )
                iosExampleBox(
                    label: "Russian fillers",
                    raw: "Мы, э, думаем, что, ээ, надо подождать.",
                    cleaned: "Мы думаем, что надо подождать."
                )
            }
            .padding(18)
            .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            IOSGuideCard(title: "Spoken commands") {
                IOSGuideRow(
                    symbol: "arrow.uturn.backward",
                    title: "\"Scratch that\" or \"отмена\"",
                    detail: "Removes the phrase or sentence you said right before it."
                )
                Divider()
                IOSGuideRow(
                    symbol: "return",
                    title: "\"New paragraph\" and \"new line\"",
                    detail: "Starts a new paragraph or adds a line break. Also works in Russian as \"новый абзац\" and \"новая строка\"."
                )
                Divider()
                IOSGuideRow(
                    symbol: "list.bullet",
                    title: "\"Bullet point\" or \"пункт списка\"",
                    detail: "Formats spoken items into a clean bulleted list."
                )
            }
        }
    }

    private func iosExampleBox(label: String, raw: String, cleaned: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(showCleaned ? cleaned : raw)
                .font(.system(.callout, design: .serif))
                .foregroundStyle(showCleaned ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            showCleaned
                ? Theme.success.opacity(colorScheme == .dark ? 0.14 : 0.08)
                : Theme.recessed(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    // MARK: - Topic 2: Any App

    private var everywhereCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSKeyboardSetupCard()
            IOSQuickTriggersCard()
        }
    }

    // MARK: - Topic 3: Voice Notes and Playback

    private var playbackAndNotesCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSGuideCard(title: "Playback and editing") {
                IOSGuideRow(
                    symbol: "play.circle",
                    title: "Tap any word to hear it",
                    detail: "Every take keeps its recording. Open a take and tap any word to jump playback straight to that moment."
                )
                Divider()
                IOSGuideRow(
                    symbol: "magnifyingglass",
                    title: "Search all takes and Spotlight",
                    detail: "Tap the search button to find any word across your takes. You can also turn on local Spotlight indexing in Settings."
                )
            }

            IOSGuideCard(title: "Transcribe voice messages and speakers") {
                IOSGuideRow(
                    symbol: "square.and.arrow.up",
                    title: "Share from Telegram, WhatsApp, or Files",
                    detail: "Share any audio or video message to OpenRamble from another app's Share sheet, or tap the menu button and choose Open Audio File."
                )
                Divider()
                IOSGuideRow(
                    symbol: "person.2.fill",
                    title: "Offline speaker identification",
                    detail: "The 14 MB speaker model bundled with OpenRamble Voice separates different voices in multi-person recordings and voice notes on this iPhone."
                )
            }
        }
    }

    // MARK: - Topic 4: Rewrite, Snippets, and Mac

    private var rewriteAndMacCards: some View {
        VStack(alignment: .leading, spacing: 14) {
            IOSGuideCard(title: "On-device rewrite and summaries") {
                IOSGuideRow(
                    symbol: "sparkles",
                    title: "Rewrite or summarize any take",
                    detail: "On iOS 26 with Apple Intelligence, open a take and tap the sparkle button to clean up, turn into bullet points, draft a short email, translate, or summarize into decisions and action items."
                )
                Divider()
                IOSGuideRow(
                    symbol: "arrow.counterclockwise",
                    title: "One-tap Restore",
                    detail: "Rewrites run strictly on this iPhone with zero cloud requests, and you can restore your original spoken words with one tap."
                )
            }

            IOSGuideCard(title: "Words, snippets, and Mac Handoff") {
                IOSGuideRow(
                    symbol: "text.book.closed",
                    title: "Words and voice snippets",
                    detail: "Teach custom names and spoken triggers in Settings under Words & Snippets. Sync them from your Mac offline with a QR code, an AirDrop file, or Continuity Handoff — or let the OpenRamble plugin in Antigravity, Claude, or Codex learn your names from your projects and show a QR code to scan."
                )
                Divider()
                IOSGuideRow(
                    symbol: "laptopcomputer.and.iphone",
                    title: "Continue a take on your Mac",
                    detail: "When you view a take on iPhone, local Apple Continuity Handoff lets you open it on your Mac over Bluetooth and peer-to-peer Wi-Fi with no cloud storage."
                )
            }
        }
    }

    // MARK: - Topic 5: Privacy

    private var privacyCards: some View {
        IOSGuideCard(title: "Zero cloud, verified in code") {
            IOSGuideRow(
                symbol: "lock.shield.fill",
                title: "Everything stays on this iPhone",
                detail: "Speech recognition, speaker labels, snippets, and rewrites run on this iPhone. There is no account, no analytics, and no telemetry."
            )
            Divider()
            IOSGuideRow(
                symbol: "doc.on.clipboard",
                title: "Local-only clipboard",
                detail: "When Copy each take is on, copied words stay on this iPhone only and are never sent to Universal Clipboard on other devices."
            )
            Divider()
            IOSGuideRow(
                symbol: "icloud.slash",
                title: "Excluded from iCloud Backup",
                detail: "Your takes, recordings, words, and models are kept out of iCloud Backup and are removed when you delete them or uninstall the app."
            )
        }
    }
}

/// Shared Keyboard Extension setup card with calm Full Access privacy explanation.
private struct IOSKeyboardSetupCard: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("OpenRamble Dictation Keyboard")
                    .font(.headline)
            }

            Text("Dictate and insert voice snippets inside Messages, Telegram, WhatsApp, Mail, Safari, and Notes.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                numberedStep(1, "Open Settings on this iPhone.")
                numberedStep(2, "Tap General, then Keyboard, then Keyboards.")
                numberedStep(3, "Tap Add New Keyboard and pick OpenRamble.")
                numberedStep(4, "Open OpenRamble in the list and turn on Allow Full Access.")
            }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.success)
                    .padding(.top, 2)
                Text("iOS requires Allow Full Access so the keyboard can hand off audio to the OpenRamble app on this iPhone. The keyboard has zero network code.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(Theme.recessed(for: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack {
                    Text("Open iOS Settings")
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Theme.recessed(for: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func numberedStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Theme.recessed(for: colorScheme), in: Circle())
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shared card showing Action Button, Control Center, Dynamic Island, and Siri/Shortcuts.
private struct IOSQuickTriggersCard: View {
    var body: some View {
        IOSGuideCard(title: "Start a take from anywhere") {
            IOSGuideRow(
                symbol: "button.vertical.left.press",
                title: "Action Button",
                detail: "Open iOS Settings, tap Action Button, choose Controls, and pick Dictate to start recording with one press."
            )
            Divider()
            IOSGuideRow(
                symbol: "switch.2",
                title: "Control Center and Lock Screen",
                detail: "Add the OpenRamble control to Control Center or your Lock Screen to start and stop takes without unlocking."
            )
            Divider()
            IOSGuideRow(
                symbol: "platter.filled.top.iphone",
                title: "Dynamic Island and Lock Screen privacy",
                detail: "Live Activities show recording status and word count only. Your spoken words never appear on the Lock Screen."
            )
            Divider()
            IOSGuideRow(
                symbol: "waveform.and.magnifyingglass",
                title: "Siri and Shortcuts",
                detail: "Use Siri to start dictation, or build a Shortcut that turns any audio file into text offline."
            )
        }
    }
}

private struct IOSGuideCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                }
            }
        }
    }
}

private struct IOSGuideRow: View {
    let symbol: String
    let title: String
    let detail: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.recessed(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
