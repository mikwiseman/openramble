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
    @State private var showsGuide = false
    @State private var showsWalkthrough = false

    var body: some View {
        @Bindable var dictation = dictation
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $dictation.copiesEachTake) {
                        row("Copy each take", tool: "ic-copy")
                    }
                } header: {
                    header("dictation")
                } footer: {
                    note("The words are ready to paste the moment they are written. They stay on this iPhone and are not shared with your other devices.")
                }

                Section {
                    NavigationLink {
                        WordsView()
                    } label: {
                        LabeledContent {
                            let count = words.entries.count + words.snippets.count
                            Text(count == 0 ? "None yet" : "\(count)")
                                .monospacedDigit()
                        } label: {
                            row("Words & Snippets", tool: "ic-words")
                        }
                    }
                } footer: {
                    note("Custom spellings and spoken triggers that expand into links or templates. Moves with the Mac app as one file.")
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        LabeledContent {
                            Image("ic-open-16").accessibilityHidden(true)
                        } label: {
                            row("Dictation Keyboard", tool: "ic-key")
                        }
                    }
                } footer: {
                    note("Turn on OpenRamble in Settings, Keyboards, with Allow Full Access, to dictate and insert snippets from any app. The keyboard has no network code.")
                }

                Section {
                    Toggle(isOn: $dictation.spotlightIndexingEnabled) {
                        row("Index takes in Spotlight", tool: "ic-search")
                    }
                } footer: {
                    note("Lets you search your takes from iOS Spotlight on this iPhone only. Turning this off removes them from Spotlight immediately.")
                }

                Section {
                    LabeledContent {
                        Text(DownloadPace.size(setup.totalByteCount))
                            .monospacedDigit()
                    } label: {
                        row(setup.modelName, tool: "ic-microphone")
                    }
                    speakers
                    Button { confirmsRemoval = true } label: {
                        row("Remove Voice Model", tool: "ic-delete")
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
                        LabeledContent {
                            Image("ic-open-16").accessibilityHidden(true)
                        } label: {
                            Text("Privacy Policy")
                        }
                    }
                    Link(destination: URL(string: "https://github.com/mikwiseman/openramble")!) {
                        LabeledContent {
                            Image("ic-open-16").accessibilityHidden(true)
                        } label: {
                            Text("Source on GitHub")
                        }
                    }
                } header: {
                    header("privacy")
                } footer: {
                    VStack(alignment: .leading, spacing: 24) {
                        note("Nothing you say leaves this iPhone. Takes, their recordings, your words and the model are kept in this app only, are not part of iCloud Backup, and are gone when you delete them or the app. The app goes online once, to download the model.")
                        Text("OpenRamble \(Self.version)")
                            .typeset(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Bauspiel.Palette.page)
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
            .confirmationDialog("Remove the voice model?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove") {
                    Task {
                        await setup.remove()
                        dismiss()
                    }
                }
            } message: {
                Text("Your takes stay. To write new ones, the model is downloaded again.")
            }
            .sheet(isPresented: $showsGuide) {
                IOSFeatureGuideSheet()
            }
            .fullScreenCover(isPresented: $showsWalkthrough) {
                IOSOnboardingFlowView {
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
                WritingDots(dot: 4)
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
                Text(total > 0 ? DownloadPace.sizes(received: received, total: total) : "speaker identification")
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        case .absent, .failed:
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent {
                    Button("download · \(DownloadPace.size(diarization.byteCount))") { diarization.download() }
                        .buttonStyle(.soft)
                } label: {
                    Text("Speaker identification")
                }
                if case let .failed(reason) = diarization.phase {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SignView(sign: .needsYou, size: 16)
                        note(reason)
                    }
                }
            }
        }
    }

    private func row(_ title: String, tool: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Tool.image(tool)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(Bauspiel.Palette.grey)
            .textCase(nil)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.grey)
            .fixedSize(horizontal: false, vertical: true)
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
