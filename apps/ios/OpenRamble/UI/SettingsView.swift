import SwiftUI

/// The few things there are to decide, and what the app promises.
struct SettingsView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(ModelSetup.self) private var setup
    @Environment(WordBook.self) private var words
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false

    var body: some View {
        @Bindable var dictation = dictation
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRow {
                        // The system's own switch colour: the app's ink is white in
                        // the dark, and so is a switch's knob.
                        Toggle(isOn: $dictation.copiesEachTake) {
                            Text("Copy each take")
                        }
                        SettingsNote("The words are ready to paste the moment they are written. They stay on this iPhone and are not shared with your other devices.")
                    }
                    SettingsRow {
                        NavigationLink {
                            WordsView()
                        } label: {
                            HStack {
                                Text("Your words")
                                Spacer()
                                Text(words.entries.isEmpty ? "None yet" : "\(words.entries.count)")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        SettingsNote("Names and terms OpenRamble should write your way. The Mac app reads the same list.")
                    }
                    SettingsRow {
                        Text("Voice model")
                        SettingsNote("Parakeet Ultra, \(setup.byteCount.formatted(.byteCount(style: .file))). It runs on this iPhone’s processor with OpenRamble’s own engine, so it works without a connection.")
                        Button("Remove Voice Model", role: .destructive) { confirmsRemoval = true }
                            .font(.callout)
                            .padding(.top, 6)
                    }
                    SettingsRow {
                        Text("Privacy")
                        SettingsNote("Nothing you say leaves this iPhone. Takes, their recordings, your words and the model are kept in this app only, are not part of iCloud Backup, and are gone when you delete them or the app. The app goes online once, to download the model.")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("OpenRamble \(Self.version) · MIT License")
                        Link("Source code", destination: URL(string: "https://github.com/mikwiseman/openramble")!)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 28)
                }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 32)
            }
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
        }
        .presentationDetents([.large])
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
            .fixedSize(horizontal: false, vertical: true)
    }
}
