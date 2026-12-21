import AppKit
import CoreText
import DictationAudio
import DictationCore
import SwiftUI
import XCTest

/// Opt-in visual review of actual views using the isolated test app and
/// sample text. With xcodebuild set TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS
/// to the output directory. No window is ordered on screen.
@MainActor
final class PaperRenderTests: XCTestCase {
    func testPaperSurfaces() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["OPENRAMBLE_RENDER_PAPER_SHOTS"]
            ?? environment["TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fontDirectory = environment["OPENRAMBLE_PAPER_FONTS"] ?? environment["TEST_RUNNER_OPENRAMBLE_PAPER_FONTS"]
        let resources = fontDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Bundle.app.resourceURL
        if let file = resources?.appending(path: "Onest.ttf") {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }

        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        L10n.shared.language = .english
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let store = DictationHistoryStore(directory: try AppPaths(root: harness.root).support().appending(path: "History"))
        let sentence = "Can we move dinner to seven? I’ll pick up the bread on my way home."
        let samples = ["The train leaves at nine.", "Please send the updated draft to Maya.", sentence]
        for (index, text) in samples.enumerated() {
            try store.record(text: text, audio: nil, limit: 10, date: Date().addingTimeInterval(Double(index - 2) * 3600))
        }
        let state = harness.makeState()
        state.addDictionaryWord(written: "OpenRamble", heardAs: "open ramble")
        state.addDictionaryWord(written: "Geologica", heardAs: "geological")
        for scheme in [ColorScheme.light, .dark] {
            let theme = scheme == .light ? "light" : "dark"
            let menu = HStack(spacing: 16) {
                ForEach([DictationState.idle, .listening, .transcribing], id: \.self) { state in
                    MenuBarLabel(
                        state: state, isDictationReady: true,
                        wordsAreWaiting: false, setupNeedsAttention: false
                    )
                }
            }
            .padding(12)
            .background(Bauspiel.Palette.page)
            try render(menu, scheme: scheme, url: directory.appending(path: "menu-\(theme).png"))

            let overlay = OverlayModel(announcer: FakeAnnouncer(), titleDelay: .milliseconds(50))
            func capsule(_ name: String) throws {
                let view = OverlayView(model: overlay).padding(24).background(Bauspiel.Palette.soft)
                try render(view, scheme: scheme, url: directory.appending(path: "\(name)-\(theme).png"))
            }
            overlay.show(.preparing, elapsed: 0)
            try capsule("preparing")
            overlay.show(.listening, elapsed: 1)
            overlay.updateInputLevel(1)
            try capsule("listening")
            overlay.show(.listening, elapsed: 17)
            overlay.setHandsFree(finishKey: "Right Command")
            try capsule("hands-free")
            overlay.setLivePreview(sentence)
            try capsule("preview")
            overlay.setHandsFree(finishKey: nil)
            overlay.show(.transcribing, elapsed: 17)
            for _ in 0..<100 where !overlay.hasLingered {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(overlay.content.mark, .working)
            try capsule("writing")
            overlay.hide()
            overlay.setWaiting(WaitingWords(words: sentence, cause: .typingProtected(by: "Terminal")))
            try capsule("protected")
            overlay.setWaiting(WaitingWords(words: String(repeating: sentence + " ", count: 40), cause: .targetChanged))
            try capsule("app-changed")
            overlay.setWaiting(WaitingWords(words: sentence, cause: .noTextField, isKeptNowhereElse: true))
            try capsule("unsaved")
            overlay.setWaiting(WaitingWords(words: sentence, cause: .noTextField, isCopied: true))
            try capsule("copied")

            for step in OnboardingStep.allCases {
                let view = OnboardingView(state: state, step: step, onFinish: {})
                try render(view, scheme: scheme, url: directory.appending(path: "onboarding-\(step)-\(theme).png"))
            }
            for pane in SettingsView.Pane.allCases {
                let view = SettingsView(state: state, pane: pane)
                try await renderWindow(view, width: 930, scheme: scheme, url: directory.appending(path: "settings-\(pane.rawValue)-\(theme).png"))
            }
            try await renderWindow(RecordingsWindow(state: state), width: 1000, scheme: scheme, url: directory.appending(path: "history-\(theme).png"))
            let entry = try XCTUnwrap(state.history.first)
            let detail = DictationDetail(state: state, entry: entry, player: HistoryAudioPlayer())
                .frame(width: 460, height: 500)
                .background(Bauspiel.Palette.page)
            try render(detail, scheme: scheme, url: directory.appending(path: "dictation-\(theme).png"))
        }

        let meetings = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let recording = MeetingRecordingMetadata(
            startedAt: .now, duration: 12, title: "Planning",
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true),
            endReason: .stoppedByUser
        )
        try meetings.write(recording)
        let transcript = MeetingTranscript(
            utterances: [
                MeetingUtterance(channel: .microphone, start: 0, end: 3, text: samples[1]),
                MeetingUtterance(channel: .system, start: 4, end: 8, text: "I’ll send it before lunch."),
                MeetingUtterance(channel: .microphone, start: 9, end: 11, text: "Thanks. See you at two.")
            ],
            decodedFrames: [.microphone: 192_000, .system: 192_000]
        )
        try meetings.write(transcript, for: recording.id)
        state.coverHistoryText = false
        state.reloadRecordings()
        for scheme in [ColorScheme.light, .dark] {
            let theme = scheme == .light ? "light" : "dark"
            try await renderWindow(
                RecordingsWindow(state: state), width: 1000, scheme: scheme,
                url: directory.appending(path: "meeting-\(theme).png")
            )
        }
    }

    // A native sidebar creates rows only after joining a window.
    private func renderWindow(_ view: some View, width: CGFloat, scheme: ColorScheme, url: URL) async throws {
        let controller = NSHostingController(rootView: view.environment(\.colorScheme, scheme))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = view is SettingsView ? L10n.tr("Settings") : L10n.mac("History")
        window.setContentSize(NSSize(width: width, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        // Include the title bar so duplicate toolbar actions are visible.
        try capture(window.contentView?.superview ?? controller.view, url: url)
    }

    private func render(_ view: some View, scheme: ColorScheme, url: URL) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme))
        host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        try capture(host, url: url)
    }

    private func capture(_ host: NSView, url: URL) throws {
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.bounds.width, 0)
        XCTAssertGreaterThan(host.bounds.height, 0)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}
