import DictationCore
import SwiftUI

/// Settings: the system's own list and switches, tinted ink, on the page
/// colour. Section heads are short labels; the version is the last line.
struct SettingsView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(ModelSetup.self) private var setup
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(WordBook.self) private var words
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false
    @State private var confirmsVoiceReset = false
    @State private var showsGuide = false
    @State private var showsWalkthrough = false
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 24

    var body: some View {
        @Bindable var dictation = dictation
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $dictation.copiesEachTake) {
                        row("Copy Each Take", tool: "ic-copy")
                    }
                    .tint(Self.switchOn)
                } header: {
                    header("dictation")
                } footer: {
                    note("The words are ready to paste the moment they are written. They stay on this iPhone and are not shared with your other devices.")
                }

                Section {
                    Toggle(isOn: $dictation.voiceLockEnabled) {
                        row("Voice Lock — Only hear my voice", tool: "ic-microphone")
                    }
                    .tint(Self.switchOn)

                    if dictation.voiceLockEnabled && !diarization.isReady {
                        speakers
                    } else if dictation.voiceLockProfile != nil {
                        Button { confirmsVoiceReset = true } label: {
                            row("Reset Voiceprint", tool: "ic-delete")
                        }
                        .confirmationDialog("Reset Voiceprint", isPresented: $confirmsVoiceReset, titleVisibility: .visible) {
                            Button("Reset Voiceprint", role: .destructive) {
                                dictation.resetVoiceLockProfile()
                            }
                        }
                    }
                } footer: {
                    noteText(Text(verbatim: voiceLockFooter))
                }

                Section {
                    NavigationLink {
                        WordsView()
                    } label: {
                        LabeledContent {
                            let count = words.entries.count + words.snippets.count
                            Group {
                                if count == 0 {
                                    Text("None yet")
                                } else {
                                    Text(count, format: .number)
                                }
                            }
                            .monospacedDigit()
                        } label: {
                            row("Your Words", tool: "ic-words")
                        }
                    }
                } footer: {
                    note("Custom spellings and spoken triggers that expand into links or templates. Moves with the Mac app as one file.")
                }

                Section {
                    Button { Self.openSettings() } label: {
                        leaving(row("Dictation Keyboard", tool: "ic-key"))
                    }
                } footer: {
                    note("Turn on OpenRamble in Settings, Keyboards, with Allow Full Access, to dictate and insert snippets from any app. The keyboard has no network code.")
                }

                Section {
                    Toggle(isOn: $dictation.spotlightIndexingEnabled) {
                        row("Show Takes in Spotlight", tool: "ic-search")
                    }
                    .tint(Self.switchOn)
                } footer: {
                    note("Lets you search your takes from iOS Spotlight on this iPhone only. Turning this off removes them from Spotlight immediately.")
                }

                // The app speaks the iPhone's language; iOS keeps a choice for
                // this app alone in its own Settings page, where this leads.
                Section {
                    Button { Self.openSettings() } label: {
                        leaving(LabeledContent {
                            Text(verbatim: Self.languageName)
                        } label: {
                            row("Language", tool: "ic-settings")
                        })
                    }
                }

                Section {
                    LabeledContent {
                        Text(DownloadPace.size(setup.byteCount))
                            .monospacedDigit()
                    } label: {
                        row(verbatim: setup.modelName, tool: "ic-microphone")
                    }
                    .accessibilityElement(children: .combine)
                    speakers
                    Button { confirmsRemoval = true } label: {
                        row("Remove Voice Model", tool: "ic-delete")
                    }
                    // On the row, so the question appears beside it.
                    .confirmationDialog("Remove the voice model?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) {
                            Task {
                                await setup.remove()
                                dismiss()
                            }
                        }
                    } message: {
                        Text("Your takes stay. To write new ones, the model is downloaded again.")
                    }
                } header: {
                    header("voice")
                } footer: {
                    note("Runs on this iPhone for offline speech recognition and speaker identification.")
                }

                Section {
                    Button { showsGuide = true } label: {
                        row("How It Works", tool: "ic-info")
                    }
                    Button { showsWalkthrough = true } label: {
                        row("Replay Walkthrough", tool: "ic-play")
                    }
                } header: {
                    header("guide")
                }

                Section {
                    Link(destination: URL(string: "https://github.com/mikwiseman/openramble#privacy")!) {
                        leaving(Text("Privacy Policy"))
                    }
                    Link(destination: URL(string: "https://github.com/mikwiseman/openramble")!) {
                        leaving(Text("Source on GitHub"))
                    }
                } header: {
                    header("privacy")
                } footer: {
                    VStack(alignment: .leading, spacing: 24) {
                        note("Nothing you say leaves this iPhone. Takes, their recordings, your words and the model are kept in this app only, are not part of iCloud Backup, and are gone when you delete them or the app. The app goes online once, to download the model.")
                        Text(verbatim: "OpenRamble \(Self.version)")
                            .typeset(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .listRowSeparatorTint(Bauspiel.Palette.divider)
            .listStyle(.insetGrouped)
            // The same air above every section head, after a note or not.
            .listSectionSpacing(24)
            .scrollContentBackground(.hidden)
            .background(Bauspiel.Palette.soft)
            .foregroundStyle(Bauspiel.Palette.ink)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("settings")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .sheet(isPresented: $showsGuide) {
                IOSFeatureGuideSheet()
            }
            .fullScreenCover(isPresented: $showsWalkthrough) {
                IOSOnboardingFlowView(isReplay: true) {
                    showsWalkthrough = false
                }
            }
        }
        .tint(Bauspiel.Palette.ink)
        .presentationDetents([.large])
    }

    /// Speaker identification, while it is not ready.
    @ViewBuilder private var speakers: some View {
        switch diarization.phase {
        case .ready:
            EmptyView()
        case .checking, .verifying, .removing:
            HStack(spacing: 8) {
                SignView(sign: .writing, size: 16)
                Text("getting speakers ready")
                    .typeset(Bauspiel.Typography.smallLabel)
            }
            .accessibilityElement(children: .combine)
        case let .downloading(received, total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ProgressBlocks(fraction: total > 0 ? Double(received) / Double(total) : 0)
                    Spacer(minLength: 0)
                    Button("cancel") { diarization.cancel() }
                        .buttonStyle(.quiet)
                }
                Text(total > 0 ? DownloadPace.sizes(received: received, total: total) : String(localized: "speaker identification"))
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        case .absent, .failed:
            VStack(alignment: .leading, spacing: 8) {
                // A row like the others: the whole row downloads.
                Button { diarization.download() } label: {
                    LabeledContent {
                        Text(DownloadPace.size(diarization.byteCount))
                            .monospacedDigit()
                    } label: {
                        row("Speaker Identification", tool: "ic-download")
                    }
                }
                .accessibilityLabel("Download speaker identification, \(DownloadPace.size(diarization.byteCount))")
                if case let .failed(reason) = diarization.phase {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SignView(sign: .needsYou, size: 16)
                        noteText(Text(reason))
                    }
                }
            }
        }
    }

    private var voiceLockFooter: String {
        guard dictation.voiceLockEnabled else {
            return String(localized: "Learns your voice locally after 12 seconds of dictation in the app and ignores other voices during pauses.")
        }
        if !diarization.isReady {
            return String(localized: "Download the optional speaker model to activate Voice Lock. Dictation stays open until it is ready.")
        }
        if let profile = dictation.voiceLockProfile, profile.isReady {
            return String(localized: "Active. Your voiceprint stays on this iPhone and is excluded from iCloud Backup.")
        }
        let learned = Int(min(
            VoiceLockGate.defaultRequiredEnrolledSeconds,
            dictation.voiceLockProfile?.enrolledSeconds ?? 0
        ).rounded(.down))
        return String(localized: "Learning your voice: \(learned) / 12 s. Dictate normally; activates automatically at 12 s.")
    }

    private func row(_ title: LocalizedStringKey, tool: String) -> some View {
        row(Text(title), tool: tool)
    }

    private func row(verbatim title: String, tool: String) -> some View {
        row(Text(verbatim: title), tool: tool)
    }

    private func row(_ title: Text, tool: String) -> some View {
        Label {
            title
        } icon: {
            icon(tool)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
    }

    /// A tool beside a row's name, sized with the text, so at the largest
    /// text no row's tool is left small.
    private func icon(_ tool: String) -> some View {
        Image(tool)
            .resizable()
            .scaledToFit()
            .frame(width: iconSide, height: iconSide)
    }

    /// A row that leaves the app: the forward arrow, grey like the system's
    /// own chevron, at the row's trailing edge at every text size.
    /// (Bauspiel's open chevron opens a pop-up, not a place.)
    private func leaving(_ label: some View) -> some View {
        HStack(spacing: 8) {
            label
            Spacer(minLength: 0)
            Image("ic-forward-16")
                .flipsForRightToLeftLayoutDirection(true)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityHidden(true)
        }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(Bauspiel.Palette.grey)
            .textCase(nil)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        noteText(Text(text))
    }

    private func noteText(_ text: Text) -> some View {
        text
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.grey)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A switch that is on is ink. The system's knob stays white, and in dark
    /// mode ink is nearly white too, so there the knob stands on grey.
    private static let switchOn = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? Bauspiel.UIPalette.grey.resolvedColor(with: traits)
            : Bauspiel.UIPalette.ink.resolvedColor(with: traits)
    })

    /// Settings, at this app's own page: its Language, and the keyboards.
    private static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// The language the app speaks now, in its own name: "Русский".
    static var languageName: String {
        AppLanguage.preferred(by: Bundle.main.preferredLocalizations).title
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
