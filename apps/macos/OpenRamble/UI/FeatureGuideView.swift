import DictationCore
import SwiftUI

/// Chapters of the interactive OpenRamble feature guide.
///
/// Shared between the final onboarding step and the standalone Guide window so
/// people can revisit every shortcut, voice command, and workflow at any time.
enum FeatureGuideTopic: String, CaseIterable, Identifiable, Sendable {
    case dictation
    case cleanVerbatim
    case appsAndEdit
    case wordsAndSnippets
    case meetingsAndScreen
    case languagesAndPrivacy

    var id: Self { self }

    var symbol: String {
        switch self {
        case .dictation: return "waveform"
        case .cleanVerbatim: return "text.badge.checkmark"
        case .appsAndEdit: return "wand.and.stars"
        case .wordsAndSnippets: return "character.book.closed"
        case .meetingsAndScreen: return "record.circle"
        case .languagesAndPrivacy: return "lock.shield"
        }
    }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .dictation:
            return L10n.tr("Dictation", language: language)
        case .cleanVerbatim:
            return L10n.tr("Clean Verbatim", language: language)
        case .appsAndEdit:
            return L10n.tr("Apps and Edit Mode", language: language)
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
        case .dictation:
            return L10n.tr("Hold to talk, hands-free mode, waiting words, and quick controls.", language: language)
        case .cleanVerbatim:
            return L10n.tr("Automatic filler removal, spoken addresses, and voice commands.", language: language)
        case .appsAndEdit:
            return L10n.tr("Per-app formatting for terminals and writing apps, plus on-device Edit Mode.", language: language)
        case .wordsAndSnippets:
            return L10n.tr("Personal dictionary spellings, spoken snippets, and local edit learning.", language: language)
        case .meetingsAndScreen:
            return L10n.tr("Meeting audio, speaker labels, summaries, screen video, and file imports.", language: language)
        case .languagesAndPrivacy:
            return L10n.tr("25 European languages, optional Hebrew, command-line tools, and zero cloud.", language: language)
        }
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selectedTopic)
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
        .padding(8)
        .groupedCardSurface(cornerRadius: 16)
    }

    private var topicHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(selectedTopic.title())
                .displayHeading(24)
                .accessibilityAddTraits(.isHeader)
            Text(selectedTopic.summary())
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var topicBody: some View {
        switch selectedTopic {
        case .dictation: dictationTopic
        case .cleanVerbatim: cleanVerbatimTopic
        case .appsAndEdit: appsAndEditTopic
        case .wordsAndSnippets: wordsAndSnippetsTopic
        case .meetingsAndScreen: meetingsAndScreenTopic
        case .languagesAndPrivacy: languagesAndPrivacyTopic
        }
    }

    // MARK: - 1. Dictation

    private var dictationTopic: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuideCard(title: L10n.tr("How to start, lock, and cancel a take")) {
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
                    detail: L10n.tr("Double-press %@ to speak without holding the key, then press it once more to finish. In Settings you can also stop automatically after a pause.", state.hotkey.title),
                    badge: "\(state.hotkey.shortTitle) ×2"
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "xmark.circle",
                    title: L10n.tr("Cancel anytime"),
                    detail: L10n.tr("Press Escape while listening or transcribing to discard the current take without pasting anything."),
                    badge: "Esc"
                )
            }

            GuideCard(title: L10n.tr("Live preview, clipboard, and waiting words")) {
                GuideFeatureRow(
                    symbol: "text.bubble",
                    title: L10n.tr("Live preview and panel placement"),
                    detail: L10n.tr("Words appear in the floating dictation panel as you speak. The panel stays hidden from screenshots and screen shares while words are visible. You can place it at the top, under the MacBook notch, or at the bottom in Settings.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "doc.on.clipboard",
                    title: L10n.tr("Your clipboard comes back"),
                    detail: L10n.tr("Right after pasting, OpenRamble restores whatever was on your clipboard, images included. Dictated text stays off Universal Clipboard and clipboard managers.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "tray.and.arrow.down",
                    title: L10n.tr("Auto-copied when no field is focused"),
                    detail: L10n.tr("If your cursor isn't in a text field, OpenRamble copies your dictation straight to this Mac's clipboard and shows a calm preview. Just click any field and press ⌘V — or find it later in the Library.")
                )
            }

            GuideCard(title: L10n.tr("Fast controls in the menu bar")) {
                GuideFeatureRow(
                    symbol: "arrow.uturn.backward",
                    title: L10n.tr("Last three takes one click away"),
                    detail: L10n.tr("Open the menu bar icon to click any of your last three takes and paste it again, or hold Option and click to copy it. Press %@ from any app to paste the newest take.", shortcutLabel(state.lastTakeShortcut, fallback: "⌃⌘V")),
                    badge: shortcutLabel(state.lastTakeShortcut, fallback: "⌃⌘V")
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
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Rule-based cleanup, never AI rewriting"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L10n.tr("Clean Verbatim deletes filler words, stutters, restarts, and spoken corrections without rewording you."))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $showCleanedExamples) {
                        Text(L10n.tr("You say")).tag(false)
                        Text(L10n.tr("OpenRamble types")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    .accessibilityLabel(L10n.tr("Compare spoken words with cleaned output"))
                }

                VStack(spacing: 8) {
                    cleanExampleRow(
                        tag: L10n.tr("Correction"),
                        raw: L10n.tr("Um, so the deploy failed, uh, scratch that, the deploy passed."),
                        cleaned: L10n.tr("The deploy passed.")
                    )
                    cleanExampleRow(
                        tag: L10n.tr("Fillers and hedges"),
                        raw: L10n.tr("So, I think we, we should, like, roll back the release."),
                        cleaned: L10n.tr("I think we should roll back the release.")
                    )
                    cleanExampleRow(
                        tag: L10n.tr("Email and links"),
                        raw: L10n.tr("Send it to john dot smith at example dot com."),
                        cleaned: L10n.tr("Send it to john.smith@example.com.")
                    )
                    cleanExampleRow(
                        tag: L10n.tr("Russian fillers"),
                        raw: "Мы, э, думаем, что, ээ, надо подождать.",
                        cleaned: "Мы думаем, что надо подождать."
                    )
                }
            }
            .padding(16)
            .groupedCardSurface(cornerRadius: 16)

            GuideCard(title: L10n.tr("Spoken commands")) {
                commandRow(
                    spoken: L10n.tr("\"Scratch that\" or \"отмена\" / \"зачеркни\""),
                    effect: L10n.tr("Removes the sentence or phrase you just said in any app.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("\"New line\" or \"новая строка\""),
                    effect: L10n.tr("Ends the take with a line break in any app.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("\"New paragraph\" or \"новый абзац\""),
                    effect: L10n.tr("Starts a new paragraph in Mail, Notes, Slack, browsers, and document editors.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("\"Bullet point\" or \"пункт списка\""),
                    effect: L10n.tr("Formats spoken items as a bulleted list in writing apps.")
                )
                BlockDivider(inset: 16)
                commandRow(
                    spoken: L10n.tr("\"Send it\" or \"отправь\""),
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
                    .foregroundStyle(.secondary)
                Spacer()
                StatusPill(
                    title: showCleanedExamples ? L10n.tr("Typed") : L10n.tr("Spoken"),
                    role: showCleanedExamples ? .success : nil
                )
            }
            Text(showCleanedExamples ? cleaned : raw)
                .font(.words(15))
                .foregroundStyle(showCleanedExamples ? .primary : .secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showCleanedExamples)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            showCleanedExamples
                ? StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.10 : 0.05)
                : SurfacePalette.recessed(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
    }

    private func commandRow(spoken: String, effect: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(spoken)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Text(effect)
                .font(.detail)
                .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                    detail: L10n.tr("Select text in any app, press %@, and say how to change it, for example \"make this shorter\", \"turn into three bullets\", or \"translate to English\". OpenRamble replaces the selection using Apple's on-device Foundation Models and never sends your text online.", shortcutLabel(state.editSelectionShortcut, fallback: "⌃⌘E")),
                    badge: shortcutLabel(state.editSelectionShortcut, fallback: "⌃⌘E")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "checkmark.seal",
                    title: L10n.tr("Regular dictation never uses an AI writer"),
                    detail: L10n.tr("Edit Mode runs only when you press %@. Ordinary dictation always stays Clean Verbatim.", shortcutLabel(state.editSelectionShortcut, fallback: "⌃⌘E"))
                )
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
                    detail: L10n.tr("Add how a word sounds and how to spell it in Settings under Dictionary. OpenRamble shares your spellings with the speech model while it listens, so names come out right the first time. Common developer terms are already built in.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "pencil.and.outline",
                    title: L10n.tr("Optional learning from your edits"),
                    detail: L10n.tr("Turn on \"Learn from your edits\" in Settings if you want OpenRamble to notice when you fix a word after pasting and suggest adding it to your dictionary. It stays off until you enable it.")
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
                    detail: L10n.tr("Connect Antigravity, Claude, or Codex in one click from Settings under Setup. Ask it to personalize OpenRamble and it scans your projects and contacts for names and companies, loads them live on Mac, and shows a QR code for your iPhone.")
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
                    detail: L10n.tr("Press %@ from any app, or choose Start Recording in the menu bar, to capture your microphone and what your Mac plays. OpenRamble transcribes while you record and labels You and Others.", shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R")),
                    badge: shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "person.2",
                    title: L10n.tr("Speaker identification and Voiceprints"),
                    detail: L10n.tr("The bundled 14 MB speaker model separates multiple voices offline. Click any speaker label in the Library to rename that person and optionally remember their voice locally for future recordings.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "phone.badge.waveform",
                    title: L10n.tr("Optional call banner and summaries"),
                    detail: L10n.tr("Turn on \"Notify when a call starts\" in Settings to see a small Record pill when Zoom, Meet, Teams, or Slack opens your microphone. OpenRamble never joins calls and never reads your calendar. On macOS 26, click Summarize on any recording to get decisions and action items on-device.")
                )
            }

            GuideCard(title: L10n.tr("Screen recording, Library, and file imports")) {
                GuideFeatureRow(
                    symbol: "rectangle.inset.filled",
                    title: L10n.tr("Record your screen with a camera bubble"),
                    detail: L10n.tr("Press %@ to record a display with optional audio and a movable camera bubble. OpenRamble saves a local MP4 video alongside the audio and transcript with zero uploads.", shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R")),
                    badge: shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "books.vertical",
                    title: L10n.tr("Library, audio files, and Spotlight"),
                    detail: L10n.tr("Open the Library to search all dictations and recordings with %@, tap any word to jump playback, star takes you want to keep, or drop M4A, MP3, WAV, MP4, and MOV files to transcribe them offline. Optional local Spotlight search can be enabled in Settings.", "⌘K"),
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
                    detail: L10n.tr("Speak English, Russian, German, French, Spanish, Italian, Polish, Ukrainian, and 17 more European languages one language per take. OpenRamble detects the language by itself.")
                )
                BlockDivider(inset: 44)
                GuideFeatureRow(
                    symbol: "character.textbox",
                    title: L10n.tr("Optional Hebrew model"),
                    detail: L10n.tr("Download Hebrew in Settings under Setup. When your Mac keyboard is set to Hebrew, OpenRamble automatically listens in Hebrew and switches back when you change keyboards.")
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
                    detail: L10n.tr("Click Copy for Agent on any recording, or click Set Up Automatically below with no terminal required. The OpenRamble plugin personalizes your Mac and iPhone dictionary from your work and can auto-publish finished meetings to Codex Sites, ChatGPT Pages, Claude or Antigravity Artifacts, or offline HTML pages with a clickable link.")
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
                    detail: L10n.tr("Recognition runs offline on OpenRamble's own local engine. There is no account, no analytics, no telemetry, and no cloud sync. The app uses the network only for model downloads you start and update checks you can disable in Settings.")
                )
            }
        }
    }

    private func shortcutLabel(_ shortcut: KeyCombination?, fallback: String) -> String {
        shortcut?.displayString ?? fallback
    }
}

/// Standalone Feature Guide window opened from Settings or the Help menu.
struct FeatureGuideWindowView: View {
    static let windowID = "guide"

    @ObservedObject var state: AppState
    @State private var selectedTopic: FeatureGuideTopic = .dictation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    BrandMarkGlyph(size: 20)
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .groupedCardSurface(cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("OpenRamble Feature Guide"))
                            .displayHeading(24)
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.tr("Every shortcut, voice command, and local tool in one place."))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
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

            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(height: GlassTokens.Stroke.hairline)
                .accessibilityHidden(true)

            HStack(spacing: 10) {
                Button(L10n.tr("Library…")) {
                    openWindow(id: RecordingsWindow.windowID)
                    WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
                }
                .buttonStyle(QuietButtonStyle())

                Button(L10n.tr("Settings…")) {
                    openWindow(id: "settings")
                    WindowFronting.raiseOpenedWindow(id: "settings")
                }
                .buttonStyle(QuietButtonStyle())

                Spacer()

                Button(L10n.tr("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .prominentActionButtonStyle()
                    .buttonBorderShape(.capsule)
            }
            .controlSize(.large)
            .padding(.horizontal, 30)
            .padding(.vertical, 16)
        }
        .frame(width: 780, height: 680)
        .background(SurfacePalette.canvas(for: colorScheme))
    }
}

// MARK: - Guide building blocks

private struct GuideTopicRow: View {
    let index: Int
    let topic: FeatureGuideTopic
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: topic.symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        isSelected
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13)
                            : SurfacePalette.recessed(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .accessibilityHidden(true)

                Text(topic.title())
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel("\(index). \(topic.title())")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var background: Color {
        if isSelected {
            return colorScheme == .dark ? Color.white.opacity(0.095) : Color.black.opacity(0.06)
        }
        if isHovered {
            return SurfacePalette.hoverFill(for: colorScheme)
        }
        return .clear
    }
}

private struct GuideCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(.secondary)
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
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let badge {
                        KeyCap(title: badge, size: .inline)
                    }
                }
                Text(detail)
                    .font(.detail)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
