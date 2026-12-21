import SwiftUI
#if canImport(AppIntents)
import AppIntents
#endif

/// Apple Watch standalone companion app for OpenRamble:
/// OLED-black Bauspiel surface with one giant tactile Record block, live timer,
/// 1-tap Moment Flag during capture, offline AAC storage, and local
/// WatchConnectivity handoff to iPhone when back in range. Zero network APIs.
#if os(watchOS)
@main
struct OpenRambleWatchApp: App {
    @State private var capture = WatchCaptureController.shared

    var body: some Scene {
        WindowGroup {
            WatchCaptureView(capture: capture)
        }
    }
}

struct WatchCaptureView: View {
    @Bindable var capture: WatchCaptureController

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                if capture.isRecording {
                    Text(capture.formattedElapsed)
                        .font(.system(.title3, design: .rounded).monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                } else {
                    Text(capture.statusLine)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // Giant 1-tap Bauspiel Record / Stop block
                Button {
                    Task { await capture.toggleRecording() }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(capture.isRecording ? Color(red: 0.72, green: 0.16, blue: 0.10) : Color(red: 1.0, green: 0.23, blue: 0.19))
                            .frame(maxWidth: .infinity, minHeight: 84)
                        if capture.isRecording {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 26, height: 26)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(capture.isRecording ? "Stop Ramble" : "Start Ramble")

                if capture.isRecording {
                    Button {
                        capture.dropFlag()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "flag.fill")
                            Text(capture.flagCount > 0 ? "Flag (\(capture.flagCount))" : "Flag")
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else if capture.pendingTransferCount > 0 {
                    Text("\(capture.pendingTransferCount) waiting for iPhone")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .onAppear {
            capture.activateTransfer()
        }
    }
}

#if canImport(AppIntents)
/// Action Button / Smart Stack intent for instant standalone Watch capture.
struct WatchDictateIntent: AppIntent {
    static let title: LocalizedStringResource = "Ramble on Watch"
    static let description = IntentDescription("Start or stop an offline voice recording on Apple Watch.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await WatchCaptureController.shared.toggleRecording()
        return .result()
    }
}

struct WatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WatchDictateIntent(),
            phrases: ["Ramble on \(.applicationName)", "Record with \(.applicationName)"],
            shortTitle: "Ramble",
            systemImageName: "waveform"
        )
    }
}
#endif
#endif
