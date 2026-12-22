import DictationCore
import SwiftUI

/// Eyes-free OLED-black pocket Walk Mode for capturing long thoughts while
/// walking or running without looking at the screen:
/// three giant blocks: Pause or Resume, Flag (with a heavy tap), Done.
struct WalkModeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 16) {
                header
                    .padding(.top, 12)

                VStack(spacing: 14) {
                    // Block 1: Pause
                    walkBlock(
                        title: dictation.isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                        subtitle: dictation.isPaused ? String(localized: "Paused") : nil,
                        icon: dictation.isPaused ? "mic.fill" : "mic.slash.fill",
                        fill: dictation.isPaused ? Color(red: 0.90, green: 0.68, blue: 0.19) : Color.white.opacity(0.12),
                        foreground: dictation.isPaused ? .black : .white
                    ) {
                        dictation.togglePauseRecording()
                    }

                    // Block 2: Moment Flag
                    walkBlock(
                        title: MomentFlag.title(count: dictation.activeMomentFlags.count),
                        subtitle: String(localized: "Mark this moment"),
                        icon: "flag.fill",
                        fill: Bauspiel.Brand.dot,
                        foreground: .white
                    ) {
                        _ = dictation.dropMomentFlag()
                    }
                    .sensoryFeedback(.impact(weight: .heavy), trigger: dictation.flagDroppedCount)

                    // Block 3: Done
                    walkBlock(
                        title: String(localized: "Done"),
                        subtitle: String(localized: "Stops listening and writes your words."),
                        icon: "checkmark",
                        fill: Color.white.opacity(0.92),
                        foreground: .black
                    ) {
                        Task {
                            await dictation.finish()
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onChange(of: dictation.phase) { _, phase in
            if phase == .idle {
                dismiss()
            }
        }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(dictation.isPaused ? Color.yellow : Bauspiel.Brand.dot)
                    .frame(width: 8, height: 8)
                Text(verbatim: ([String(localized: "Walk Mode")]
                    + (dictation.ghostModeEnabled ? [String(localized: "Ghost")] : [])).dotted)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer()
            RunningTime(tint: .white)
        }
        .padding(.horizontal, 22)
    }

    private func walkBlock(
        title: String,
        subtitle: String?,
        icon: String,
        fill: Color,
        foreground: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .semibold))
                Text(title)
                    .typeset(Bauspiel.Typography.title)
                if let subtitle {
                    Text(subtitle)
                        .typeset(Bauspiel.Typography.note)
                        .multilineTextAlignment(.center)
                        .opacity(0.75)
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(CapturePress())
        .accessibilityLabel(title)
        .accessibilityHint(subtitle ?? "")
    }
}
