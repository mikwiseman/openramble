import DictationCore
import SwiftUI

/// Chapters of the interactive OpenRamble feature guide.
///
/// Shared between the final onboarding step and the standalone Guide window so
/// people can revisit every shortcut, voice command, and workflow at any time.
enum FeatureGuideTopic: String, CaseIterable, Identifiable, Sendable {
    case noisyRooms
    case dictation
    case cleanVerbatim
    case appsAndEdit
    case wordsAndSnippets
    case meetingsAndScreen
    case languagesAndPrivacy

    var id: Self { self }

    var symbol: String {
        switch self {
        case .noisyRooms: return "person.wave.2"
        case .dictation: return "mic"
        case .cleanVerbatim: return "text.badge.checkmark"
        case .appsAndEdit: return "wand.and.stars"
        case .wordsAndSnippets: return "character.book.closed"
        case .meetingsAndScreen: return "person.2"
        case .languagesAndPrivacy: return "laptopcomputer"
        }
    }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .noisyRooms:
            return L10n.tr("Noisy rooms", language: language)
        case .dictation:
            return L10n.tr("Dictation", language: language)
        case .cleanVerbatim:
            return L10n.tr("Clean-up", language: language)
        case .appsAndEdit:
            return L10n.tr("Apps and editing by voice", language: language)
        case .wordsAndSnippets:
            return L10n.tr("Words and snippets", language: language)
        case .meetingsAndScreen:
            return L10n.tr("Meetings and screen", language: language)
        case .languagesAndPrivacy:
            return L10n.tr("Languages, CLI, and privacy", language: language)
        }
    }

    func summary(language: AppLanguage? = nil) -> String {
        switch self {
        case .noisyRooms:
            return L10n.tr("Follows your voice and leaves out everyone else.", language: language)
        case .dictation:
            return L10n.tr("Hold to talk, hands-free mode, waiting words, and quick controls.", language: language)
        case .cleanVerbatim:
            return L10n.tr("Automatic filler removal, spoken addresses, and voice commands.", language: language)
        case .appsAndEdit:
            return L10n.tr("Per-app formatting for terminals and writing apps, plus on-device editing by voice.", language: language)
        case .wordsAndSnippets:
            return L10n.tr("Personal dictionary spellings, spoken snippets, and local edit learning.", language: language)
        case .meetingsAndScreen:
            return L10n.tr("Meeting audio, speaker labels, summaries, screen video, and file imports.", language: language)
        case .languagesAndPrivacy:
            return L10n.tr("25 European languages, optional Hebrew, command-line tools, and zero cloud.", language: language)
        }
    }
}

/// What the guide shows being cleaned: what is said, and what is typed.
///
/// A test puts every pair through the shipping text pipeline, in English and
/// in Russian, so the page cannot show a result the app does not produce.
struct CleanUpExample {
    let tag: String
    let raw: String
    let cleaned: String

    static func all(language: AppLanguage? = nil) -> [CleanUpExample] {
        [
            CleanUpExample(
                tag: L10n.tr("Correction", language: language),
                raw: L10n.tr("Um, so the deploy failed, uh, scratch that, the deploy passed.", language: language),
                cleaned: L10n.tr("The deploy passed.", language: language)
            ),
            CleanUpExample(
                tag: L10n.tr("Fillers and hedges", language: language),
                raw: L10n.tr("So, I think we, we should, like, roll back the release.", language: language),
                cleaned: L10n.tr("I think we should roll back the release.", language: language)
            ),
            CleanUpExample(
                tag: L10n.tr("Email and links", language: language),
                raw: L10n.tr("Send it to john dot smith at example dot com.", language: language),
                cleaned: L10n.tr("Send it to john.smith@example.com.", language: language)
            ),
            CleanUpExample(
                tag: L10n.tr("Russian fillers", language: language),
                raw: "Мы, э, думаем, что, ээ, надо подождать.",
                cleaned: "Мы думаем, что надо подождать."
            ),
        ]
    }
}

/// Interactive two-column feature guide showing live shortcuts and concrete examples.
struct FeatureGuideView: View {
    @ObservedObject var state: AppState
    @Binding var selectedTopic: FeatureGuideTopic

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showCleanedExamples = true

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            topicRail
                .frame(width: 196)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    topicHeader
                    topicBody
                }
                .padding(.bottom, 12)
                .id(selectedTopic)
                .transition(reduceMotion ? .identity : .opacity)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: selectedTopic)
    }

    // MARK: - Topic rail

    private var topicRail: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(FeatureGuideTopic.allCases.enumerated()), id: \.element.id) { index, topic in
                GuideTopicRow(
                    index: index + 1,
                    topic: topic,
                    isSelected: topic == selectedTopic
                ) {
                    selectedTopic = topic
                }
            }
        }
    }

    private var topicHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            PageTitle(selectedTopic.title(), role: Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(selectedTopic.summary())
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var topicBody: some View {
        switch selectedTopic {
        case .noisyRooms: noisyRoomsTopic
        case .dictation: dictationTopic
        case .cleanVerbatim: cleanVerbatimTopic
        case .appsAndEdit: appsAndEditTopic
        case .wordsAndSnippets: wordsAndSnippetsTopic
        case .meetingsAndScreen: meetingsAndScreenTopic
        case .languagesAndPrivacy: languagesAndPrivacyTopic
        }
    }

    // MARK: - 0. Noisy rooms

    private var noisyRoomsTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("Noisy rooms")) {
                GuideFeatureRow(
                    symbol: "person.wave.2",
                    title: L10n.tr("Voice Lock"),
                    detail: L10n.tr("Ramble learns your voice in about 15 seconds. After that it writes what you say and leaves out people talking near you.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "mic",
                    title: L10n.tr("One profile per microphone"),
                    detail: L10n.tr("Teach each microphone you use. Ramble tells you when it has not heard you on one yet.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "text.bubble",
                    title: L10n.tr("You are told"),
                    detail: L10n.tr("When a voice is left out, a short note says so. If Ramble gets it wrong, “Type it anyway” brings the words back.")
                )
            }
        }
    }

    // MARK: - 1. Dictation

    private var dictationTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("How to start, lock, and cancel a dictation")) {
                GuideFeatureRow(
                    symbol: "hand.tap",
                    title: L10n.tr("Hold to talk"),
                    detail: L10n.tr("Hold %@, speak, and let go. Your words land at the cursor in any app that accepts text.", state.hotkey.title),
                    badge: state.hotkey.shortTitle
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "lock.open",
                    title: L10n.tr("Hands-free mode"),
                    detail: L10n.tr("Press %@ twice for hands-free. Press it once more to finish. In Settings you can also stop automatically after a pause.", state.hotkey.title),
                    badge: "\(state.hotkey.shortTitle) ×2"
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "xmark.circle",
                    title: L10n.tr("Cancel anytime"),
                    detail: L10n.tr("Press Escape while listening or transcribing to discard the current dictation without pasting anything."),
                    badge: "Esc"
                )
            }

            GuideCard(title: L10n.tr("Live preview, clipboard, and waiting words")) {
                GuideFeatureRow(
                    symbol: "text.bubble",
                    title: L10n.tr("Live preview and panel placement"),
                    detail: L10n.tr("Words appear in the dictation pill as you speak. The pill stays hidden from screenshots and screen shares while words are visible. You can place it at the top, under the MacBook notch, or at the bottom in Settings.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "doc.on.clipboard",
                    title: L10n.tr("Your clipboard comes back"),
                    detail: L10n.tr("Right after pasting, Ramble restores whatever was on your clipboard, images included. Dictated text stays off Universal Clipboard and clipboard managers.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "tray.and.arrow.down",
                    title: L10n.tr("Auto-copied when no field is focused"),
                    detail: L10n.mac("If your cursor isn’t in a text field, Ramble copies your dictation straight to this Mac’s clipboard and shows a calm preview. Just click any field and press ⌘V, or find it later in History.")
                )
            }

            GuideCard(title: L10n.tr("Fast controls in the menu bar")) {
                GuideFeatureRow(
                    symbol: "arrow.uturn.backward",
                    title: L10n.tr("Your last dictation, one shortcut away"),
                    detail: state.lastTakeShortcut.map { L10n.tr("Open the menu bar icon to paste your last dictation again, or hold Option and click to copy it. Press %@ from any app to paste the newest dictation.", $0.displayString) } ?? OnboardingTourKeys.setupHint(),
                    badge: state.lastTakeShortcut?.displayString
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "mic",
                    title: L10n.tr("Instant microphone switcher"),
                    detail: L10n.tr("Switch between your Mac microphone, AirPods, or a USB microphone directly from the menu bar without opening Settings. Long dictations over five minutes stream while you keep talking.")
                )
            }
        }
    }

    // MARK: - 2. Clean Verbatim

    private var cleanVerbatimTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The rules below are written for English and Russian speech. In
            // any other language the page says so before it shows them.
            if !OnboardingDemo.cleansUp() {
                Text(L10n.tr("Clean-up and spoken commands work when you speak English or Russian."))
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Rule-based Clean-up, never AI rewriting"))
                            .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                        Text(L10n.tr("Clean-up deletes filler words, stutters, restarts, and spoken corrections without rewording you."))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $showCleanedExamples) {
                        Text(L10n.tr("You say")).tag(false)
                        Text(L10n.tr("Ramble types")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    .accessibilityLabel(L10n.tr("Compare spoken words with cleaned output"))
                }

                VStack(spacing: 8) {
                    ForEach(CleanUpExample.all(), id: \.raw) { example in
                        cleanExampleRow(tag: example.tag, raw: example.raw, cleaned: example.cleaned)
                    }
                }
            }
            .padding(16)
            .groupedCardSurface(cornerRadius: 16)

            GuideCard(title: L10n.tr("Spoken commands")) {
                commandRow(
                    spoken: L10n.tr("“Scratch that”"),
                    effect: L10n.tr("Removes the sentence or phrase you just said in any app.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("“New line”"),
                    effect: L10n.tr("Ends the take with a line break in any app.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("“New paragraph”"),
                    effect: L10n.tr("Starts a new paragraph in Mail, Notes, Slack, browsers, and document editors.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("“Bullet point”"),
                    effect: L10n.tr("Formats spoken items as a bulleted list in writing apps.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("“Send it”"),
                    effect: L10n.tr("Presses Return after pasting in terminal apps only, never in writing apps.")
                )
            }
        }
    }

    private func cleanExampleRow(tag: String, raw: String, cleaned: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(tag)
                    .font(.small.weight(.semibold))
                    .foregroundStyle(Bauspiel.Palette.grey)
                Spacer()
                StatusPill(
                    title: showCleanedExamples ? L10n.tr("Typed") : L10n.tr("Spoken"),
                    role: showCleanedExamples ? .success : nil
                )
            }
            Text(showCleanedExamples ? cleaned : raw)
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(showCleanedExamples ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: showCleanedExamples)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
    }

    private func commandRow(spoken: String, effect: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(spoken)
                .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                .foregroundStyle(Bauspiel.Palette.ink)
            Text(effect)
                .font(.detail)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 3. Apps and Edit Mode

    private var appsAndEditTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("Formatting adapts to the app in front")) {
                GuideFeatureRow(
                    symbol: "terminal",
                    title: L10n.tr("Code editors and terminals"),
                    detail: L10n.tr("Terminal, iTerm2, Warp, Ghostty, Cursor, VS Code, and Xcode stay in Verbatim mode on one line so an unexpected line break never runs a command. Text in backticks, file paths, and code identifiers is left alone.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "doc.plaintext",
                    title: L10n.tr("Writing and chat apps"),
                    detail: L10n.tr("Mail, Notes, Slack, browsers, and document editors use Prose mode with spoken paragraphs, pauses for new paragraphs, and bullet lists. You can override the mode for any app in Settings.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "return",
                    title: L10n.tr("Send prompts to Claude Code or Codex by voice"),
                    detail: L10n.tr("In a terminal app, end your sentence with \"Send it\" or \"Press enter\" to paste and press Return automatically. Saying \"send it\" in the middle of a sentence keeps it as ordinary text.")
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(L10n.tr("On-device Edit Mode"))
                        .font(.sectionTitle)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Spacer()
                    StatusPill(
                        title: state.isOnDeviceIntelligenceAvailable
                            ? L10n.tr("Available on this Mac")
                            : L10n.tr("Needs macOS 26 and Apple Intelligence"),
                        role: state.isOnDeviceIntelligenceAvailable ? .success : nil
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

                BlockDivider(inset: 16)

                GuideFeatureRow(
                    symbol: "wand.and.stars",
                    title: L10n.tr("Rewrite selected text by voice"),
                    detail: state.editSelectionShortcut.map { L10n.tr("Select text in any app, press %@, and say how to change it, for example \"make this shorter\", \"turn into three bullets\", or \"translate to English\". Ramble replaces the selection using Apple’s on-device Foundation Models and never sends your text online.", $0.displayString) } ?? OnboardingTourKeys.setupHint(),
                    badge: state.editSelectionShortcut?.displayString
                )
                if let shortcut = state.editSelectionShortcut {
                    BlockDivider(inset: 44)
                    GuideFeatureRow(
                        symbol: "checkmark.seal",
                        title: L10n.tr("Regular dictation never uses an AI writer"),
                        detail: L10n.tr("Edit by voice runs only when you press %@. Ordinary dictation uses rule-based Clean-up.", shortcut.displayString)
                    )
                }
            }
            .groupedCardSurface(cornerRadius: 16)
        }
    }

    // MARK: - 4. Words and snippets

    private var wordsAndSnippetsTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("Personal dictionary")) {
                GuideFeatureRow(
                    symbol: "character.book.closed",
                    title: L10n.tr("Teach names, products, and acronyms"),
                    detail: L10n.tr("Add how a word sounds and how to spell it in Settings under Dictionary. Ramble shares your spellings with the speech model while it listens, so names come out right the first time. Common developer terms are already built in.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "pencil.and.outline",
                    title: L10n.tr("Optional learning from your edits"),
                    detail: L10n.tr("Turn on \"Learn from your edits\" in Settings if you want Ramble to notice when you fix a word after pasting and suggest adding it to your dictionary. It stays off until you enable it.")
                )
            }

            GuideCard(title: L10n.tr("Voice snippets and sharing")) {
                GuideFeatureRow(
                    symbol: "bolt.horizontal",
                    title: L10n.tr("Expand short spoken triggers"),
                    detail: L10n.tr("Bind a short phrase such as \"my calendar\" or \"shipping address\" to an exact link, email address, or text block. Snippets expand offline in under a millisecond.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "square.and.arrow.up",
                    title: L10n.tr("Move your list between Mac and iPhone"),
                    detail: L10n.tr("Open Settings under Dictionary and click Sync to iPhone to transfer words and snippets offline with a QR code, AirDrop file, or Apple Continuity Handoff. Nothing goes through a cloud account.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "sparkles",
                    title: L10n.tr("Personalize automatically with AI"),
                    detail: L10n.tr("Connect Antigravity, Claude, or Codex in one click from Settings under Setup. Ask it to personalize Ramble and it scans your projects and contacts for names and companies, loads them live on Mac, and shows a QR code for your iPhone.")
                )
            }
        }
    }

    // MARK: - 5. Meetings and screen

    private var meetingsAndScreenTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("Meeting recorder and speaker labels")) {
                GuideFeatureRow(
                    symbol: "record.circle",
                    title: L10n.tr("Record both sides of a call locally"),
                    detail: state.recordingShortcut.map { L10n.tr("Press %@ from any app, or choose Start recording in the menu bar, to capture your microphone and what your Mac plays. Ramble transcribes while you record and labels You and Others.", $0.displayString) } ?? OnboardingTourKeys.setupHint(),
                    badge: state.recordingShortcut?.displayString
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "person.2",
                    title: L10n.tr("Speaker identification and saved speakers"),
                    detail: L10n.mac("A small speaker model, downloaded with the speech model, tells voices apart on this Mac.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "phone.badge.waveform",
                    title: L10n.tr("Optional call banner and summaries"),
                    detail: L10n.tr("Turn on \"Notify when a call starts\" in Settings to see a call banner when Zoom, Meet, Teams, or Slack opens your microphone. Ramble never joins calls and never reads your calendar. On macOS 26, click Summarize on any recording to get decisions and action items on this Mac.")
                )
            }

            GuideCard(title: L10n.mac("Screen recording, History, and file imports")) {
                GuideFeatureRow(
                    symbol: "rectangle.inset.filled",
                    title: L10n.tr("Record your screen with a camera bubble"),
                    detail: state.screenRecordingShortcut.map { L10n.tr("Press %@ to record a display with optional audio and a movable camera bubble. Ramble saves a local MP4 video alongside the audio and transcript with zero uploads.", $0.displayString) } ?? OnboardingTourKeys.setupHint(),
                    badge: state.screenRecordingShortcut?.displayString
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "books.vertical",
                    title: L10n.mac("History, audio files, and Spotlight"),
                    detail: L10n.mac("Open History to search all dictations and recordings with %@, tap any word to jump playback, pin the dictations you want, or drop M4A, MP3, WAV, MP4, and MOV files to transcribe them offline. Optional local Spotlight search can be enabled in Settings.", "⌘K"),
                    badge: "⌘K"
                )
            }
        }
    }

    // MARK: - 6. Languages, CLI and privacy

    private var languagesAndPrivacyTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("Languages without a language switch")) {
                GuideFeatureRow(
                    symbol: "globe",
                    title: L10n.tr("25 European languages detected automatically"),
                    detail: L10n.tr("Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, and 17 more European languages one language per dictation. Ramble detects the language by itself.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "character.textbox",
                    title: L10n.tr("Optional Hebrew model"),
                    detail: L10n.tr("Download Hebrew in Settings under Setup. When your Mac keyboard is set to Hebrew, Ramble automatically listens in Hebrew and switches back when you change keyboards.")
                )
            }

            GuideCard(title: L10n.tr("Command-line tool and AI agents")) {
                GuideFeatureRow(
                    symbol: "chevron.left.forwardslash.chevron.right",
                    title: L10n.tr("Install the openramble CLI"),
                    detail: L10n.tr("In Settings under Setup, install the command-line tool to transcribe audio files into plain text, JSON with word timestamps, SRT, or VTT subtitles, or run --diarize for speaker labels.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "doc.on.doc",
                    title: L10n.tr("Use transcripts with Antigravity, Claude Code, and Codex"),
                    detail: L10n.tr("Click Copy for agent on any recording, or click Connect below with no terminal required. The Ramble plugin personalizes your Mac and iPhone dictionary from your work and can auto-publish finished meetings to Codex Sites, ChatGPT Pages, Claude or Antigravity Artifacts, or offline HTML pages with a clickable link.")
                )
                BlockDivider(inset: 44)
                BlockCell {
                    AIQuickConnectRow()
                        .padding(.leading, 34)
                }
            }

            GuideCard(title: L10n.tr("Verified local privacy")) {
                GuideFeatureRow(
                    symbol: "lock.shield.fill",
                    title: L10n.tr("Speech and text stay on this Mac"),
                    detail: L10n.tr("Recognition runs offline on Ramble’s own local engine. There is no account, no analytics, no telemetry, and no cloud sync. The app uses the network only for model downloads you start and update checks you can disable in Settings.")
                )
            }
        }
    }
}

/// Standalone Feature Guide window opened from Settings or the Help menu.
struct FeatureGuideWindowView: View {
    static let windowID = "guide"

    @ObservedObject var state: AppState
    @State private var selectedTopic: FeatureGuideTopic = .noisyRooms
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    BrandMarkGlyph(size: 32)
                        .frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        LabelText(L10n.tr("How Ramble works"), role: Bauspiel.Typography.title)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.tr("Every shortcut, voice command, and local tool in one place."))
                            .bauspiel(Bauspiel.Typography.body)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 26)
            .padding(.bottom, 16)

            FeatureGuideView(state: state, selectedTopic: $selectedTopic)
                .padding(.horizontal, 30)
                .padding(.bottom, 12)

            BlockDivider(inset: 0)

            HStack(spacing: 10) {
                Button(L10n.mac("History")) {
                    openWindow(id: RecordingsWindow.windowID)
                    WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
                }
                .buttonStyle(QuietButtonStyle())

                Button {
                    openWindow(id: "settings")
                    WindowFronting.raiseOpenedWindow(id: "settings")
                } label: {
                    LabelText(L10n.tr("Settings…"))
                }
                .buttonStyle(QuietButtonStyle())

                Spacer()

                Button(L10n.tr("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .prominentActionButtonStyle()
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 16)
        }
        .frame(width: 780, height: 680)
        .background { NeutralSurface() }
        .tint(Bauspiel.Palette.ink)
    }
}

// MARK: - Guide building blocks

/// A chapter in the rail. The chosen one is soft with the 3 pt ink bar.
private struct GuideTopicRow: View {
    let index: Int
    let topic: FeatureGuideTopic
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                ToolIcon(symbol: topic.symbol)
                    .foregroundStyle(Bauspiel.Palette.ink)

                LabelText(topic.title())
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Bauspiel.Palette.soft : (isHovered ? Bauspiel.Palette.soft : .clear), in: shape)
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle()
                        .fill(Bauspiel.Palette.ink)
                        .frame(width: Bauspiel.Line.selectionBar)
                }
            }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isSelected)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isHovered)
        .accessibilityLabel("\(index). \(topic.title())")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct GuideCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Bauspiel.Palette.grey)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

            BlockDivider(inset: 16)

            content
        }
        .groupedCardSurface(cornerRadius: 16)
    }
}

private struct GuideFeatureRow: View {
    let symbol: String
    let title: String
    let detail: String
    var badge: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RowIconBadge(symbol: symbol)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let badge {
                        KeyCap(title: badge, size: .inline)
                    }
                }
                Text(detail)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
