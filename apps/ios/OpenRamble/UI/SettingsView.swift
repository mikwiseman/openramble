import SwiftUI

/// Grouped architectural settings matching macOS's calm craft.
struct SettingsView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(ModelSetup.self) private var setup
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(WordBook.self) private var words
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var confirmsRemoval = false
    @State private var confirmsDiarizationRemoval = false

    var body: some View {
        @Bindable var dictation = dictation
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Identity header card
                    HStack(spacing: 14) {
                        BrandMarkGlyph(size: 26)
                            .foregroundStyle(Color(white: 0.08))
                            .frame(width: 50, height: 50)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                            }
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.08), radius: 6, y: 2)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("OpenRamble")
                                .font(.system(.title3, design: .serif))
                                .tracking(-0.3)
                            HStack(spacing: 6) {
                                Text("Version \(Self.version)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 3) {
                                    Image(systemName: "checkmark.shield.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("100% On-Device")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(Theme.success)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Theme.success.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
                            }
                        }
                        Spacer()
                    }
                    .padding(16)
                    .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    // Dictation behavior and personal dictionary
                    cardSection(title: "Dictation") {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                // The system's own switch colour: the app's ink is white in
                                // the dark, and so is a switch's knob.
                                Toggle(isOn: $dictation.copiesEachTake) {
                                    Label("Copy each take", systemImage: "doc.on.clipboard")
                                        .font(.body.weight(.medium))
                                }
                                SettingsNote("The words are ready to paste the moment they are written. They stay on this iPhone and are not shared with your other devices.")
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                NavigationLink {
                                    WordsView()
                                } label: {
                                    HStack(spacing: 10) {
                                        Label("Words & Snippets", systemImage: "text.book.closed")
                                            .font(.body.weight(.medium))
                                        Spacer()
                                        let totalCount = words.entries.count + words.snippets.count
                                        Text(totalCount == 0 ? "None yet" : "\(totalCount)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                SettingsNote("Custom spellings and spoken triggers that expand into links or templates. Moves with the Mac app as one file.")
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    if let url = URL(string: UIApplication.openSettingsURLString) {
                                        UIApplication.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Label("Dictation Keyboard", systemImage: "keyboard")
                                            .font(.body.weight(.medium))
                                        Spacer()
                                        Text("Set Up")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                SettingsNote("Enable OpenRamble in Settings → Keyboards with Allow Full Access to dictate and insert snippets from any app. The keyboard has zero network code.")
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 8) {
                                Toggle(isOn: $dictation.spotlightIndexingEnabled) {
                                    Label("Index takes in Spotlight", systemImage: "magnifyingglass")
                                        .font(.body.weight(.medium))
                                }
                                SettingsNote("Lets you search your takes from iOS Spotlight on this iPhone only. Turning this off removes them from Spotlight immediately.")
                            }
                        }
                    }

                    // Voice model
                    cardSection(title: "Voice model") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "waveform.circle.fill")
                                    .foregroundStyle(Theme.success)
                                Text("Parakeet Ultra")
                                    .font(.body.weight(.medium))
                                Spacer()
                                Text(setup.byteCount.formatted(.byteCount(style: .file)))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            SettingsNote("Runs on this iPhone's processor with OpenRamble's own engine, so it works completely offline.")

                            Divider().padding(.vertical, 2)

                            Button("Remove Voice Model", role: .destructive) { confirmsRemoval = true }
                                .font(.subheadline.weight(.medium))
                        }
                    }

                    // Speaker identification (optional 14 MB on-device diarization)
                    cardSection(title: "Speaker identification") {
                        VStack(alignment: .leading, spacing: 10) {
                            switch diarization.phase {
                            case .checking:
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking speaker model…")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            case .ready:
                                HStack(spacing: 8) {
                                    Image(systemName: "person.2.wave.2.fill")
                                        .foregroundStyle(Theme.success)
                                    Text("Speaker model ready")
                                        .font(.body.weight(.medium))
                                    Spacer()
                                    Text(diarization.byteCount.formatted(.byteCount(style: .file)))
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                SettingsNote("Open any take with audio and choose Identify Speakers to separate voices completely offline.")
                                Divider().padding(.vertical, 2)
                                Button("Remove Speaker Model", role: .destructive) { confirmsDiarizationRemoval = true }
                                    .font(.subheadline.weight(.medium))
                            case let .downloading(received, total):
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Downloading speaker model…")
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Button("Cancel") { diarization.cancel() }
                                            .font(.subheadline)
                                    }
                                    if total > 0 {
                                        ProgressView(value: Double(received), total: Double(total))
                                    } else {
                                        ProgressView()
                                    }
                                }
                            case .verifying:
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking files…")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            case .removing:
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Removing speaker model…")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            case .absent, .failed:
                                HStack(spacing: 8) {
                                    Image(systemName: "person.2.wave.2")
                                        .foregroundStyle(.secondary)
                                    Text("Identify multiple speakers")
                                        .font(.body.weight(.medium))
                                    Spacer()
                                    Text(diarization.byteCount.formatted(.byteCount(style: .file)))
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if case let .failed(reason) = diarization.phase {
                                    SettingsNote(reason)
                                } else {
                                    SettingsNote("Optional 14 MB CoreML model that labels separate speakers in voice notes and imported audio completely offline.")
                                }
                                Button("Download Speaker Model") { diarization.download() }
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.top, 2)
                            }
                        }
                    }

                    // Privacy & source
                    cardSection(title: "Privacy") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "lock.shield.fill")
                                    .foregroundStyle(Theme.success)
                                    .padding(.top, 2)
                                SettingsNote("Nothing you say leaves this iPhone. Takes, their recordings, your words and the model are kept in this app only, are not part of iCloud Backup, and are gone when you delete them or the app. The app goes online once, to download the model.")
                            }

                            Divider().padding(.vertical, 2)

                            Link(destination: URL(string: "https://github.com/mikwiseman/openramble")!) {
                                HStack {
                                    Text("View source on GitHub")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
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
            .confirmationDialog("Remove the speaker model?", isPresented: $confirmsDiarizationRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    Task { await diarization.remove() }
                }
            } message: {
                Text("Your takes stay. Identifying speakers requires downloading the 14 MB model again.")
            }
        }
        .presentationDetents([.large])
    }

    private func cardSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    if contrast == .increased {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                    }
                }
        }
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// A row is air and a hairline, never a box.
struct SettingsRow<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 22)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.primary.opacity(GlassTokens.Stroke.opacity(increasedContrast: contrast == .increased)))
                .frame(height: GlassTokens.Stroke.hairline)
        }
    }
}

struct SettingsNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
