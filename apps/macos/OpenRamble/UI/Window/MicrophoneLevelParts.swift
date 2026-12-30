import DictationCore
import SwiftUI

/// The control of the microphone, where a person whispers and in Settings. It is the
/// one place in Ramble where something is drawn instead of pressed, because it is the
/// Mac's own control and looks like it there.
struct MicrophoneLevelSlider: View {
    let microphones: Microphones
    let level: MicrophoneLevel

    nonisolated static func title(language: AppLanguage? = nil) -> String {
        L10n.mac("Microphone level", language: language)
    }

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { level.position }, set: { microphones.turn(to: $0) }), in: 0 ... 1)
                .labelsHidden()
                .tint(Bauspiel.Palette.ink)
                .frame(width: 160)
                .accessibilityLabel(Self.title())
                .accessibilityValue(level.share)
            Text(verbatim: MicrophoneLevel.share(1))
                .hidden()
                .overlay(alignment: .trailing) { Text(verbatim: level.share) }
                .written(WindowType.small, Bauspiel.Palette.secondary)
                .monospacedDigit()
                .accessibilityHidden(true)
        }
    }
}

/// Only where it stands low: how low, and one click that turns it up. Then what that did.
struct LowMicrophone: View {
    var state: AppState
    let microphones: Microphones

    var body: some View {
        if let told = state.louderMicrophone {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SignView(sign: .done, size: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(told).written(WindowType.small).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: WindowSize.pill)
            .accessibilityElement(children: .combine)
            .onAppear { AccessibilityNotification.Announcement(told).post() }
        } else if microphones.isLow, let level = microphones.level {
            offer(level)
        }
    }

    private func offer(_ level: MicrophoneLevel) -> some View {
        FlowRow(spacing: 14, lineSpacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SignView(sign: .need, size: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(level.advice).written(WindowType.small).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: WindowSize.pill)
            .accessibilityElement(children: .combine)
            Button(MicrophoneLevel.turnUpTitle) { microphones.turnUp() }.buttonStyle(.pill)
        }
    }
}

extension View {
    /// Asks how the microphones stand while this is shown.
    func watches(_ microphones: Microphones, of state: AppState) -> some View {
        onAppear { microphones.start(for: state) }
            .onDisappear { microphones.stop() }
            .onChange(of: state.inputDeviceUID) { microphones.ask() }
    }
}
