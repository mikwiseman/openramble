import DictationCore
import SwiftUI

/// Recording without looking: a black page and three blocks, each as wide as
/// the screen and always in the same place, so that a thumb finds them in a
/// pocket or on a run. Each answers with a tap of its own on the hand.
struct WalkModeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private static let time = Bauspiel.Typography.Role(
        face: .label, size: 56, lineHeight: 64, tracking: 0, tabular: true, textStyle: .largeTitle
    )

    var body: some View {
        VStack(spacing: 12) {
            header.padding(.vertical, 12)
            block(
                Text(dictation.isPaused ? "Resume" : "Pause"), symbol: dictation.isPaused ? "mic" : "pause",
                leads: dictation.isPaused, action: { dictation.togglePauseRecording() }
            )
            .sensoryFeedback(.impact(weight: .medium), trigger: dictation.isPaused)
            block(Text(verbatim: MomentFlag.title(count: dictation.activeMomentFlags.count)), symbol: "flag", leads: false) {
                _ = dictation.dropMomentFlag()
            }
            .accessibilityHint("Mark this moment")
            .sensoryFeedback(.impact(weight: .heavy), trigger: dictation.flagDroppedCount)
            block(Text("Done"), symbol: "checkmark", leads: !dictation.isPaused) {
                // The page leaves when the microphone is off.
                Task { await dictation.finish() }
            }
            .accessibilityHint("Stops listening and writes your words.")
        }
        .padding(16)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onChange(of: dictation.phase) { _, phase in if phase == .idle { dismiss() } }
    }

    /// The red light burns only while the microphone is open.
    private var header: some View {
        VStack(spacing: 0) {
            RunningTime(role: Self.time)
            HStack(spacing: 8) {
                if !dictation.isPaused { Circle().fill(Bauspiel.Brand.dot).frame(width: 8, height: 8) }
                Text(dictation.isPaused ? "Paused" : "Listening").typeset(Bauspiel.Typography.label)
            }
            .foregroundStyle(Bauspiel.Palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// `leads` marks the one thing to do next: it is light on the black page.
    private func block(
        _ title: Text, symbol: String, leads: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // Lying on its side the screen has no height for two lines.
            (verticalSizeClass == .compact ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))) {
                Image(systemName: symbol).font(.system(size: 34, weight: .medium)).accessibilityHidden(true)
                title.typeset(Bauspiel.Typography.title).multilineTextAlignment(.center)
            }
            .foregroundStyle(leads ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(leads ? Bauspiel.Palette.ink : Bauspiel.Palette.raised, in: .rect(cornerRadius: 28))
            .contentShape(.rect(cornerRadius: 28))
        }
        .buttonStyle(CapturePress())
    }
}
