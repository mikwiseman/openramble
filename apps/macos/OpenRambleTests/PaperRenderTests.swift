import AppKit
import CoreText
import DictationCore
import SwiftUI
import XCTest

/// Opt-in visual review of the menu bar label and the overlay with sample
/// text. The pages of the window are drawn by `WindowPicturesTests`. With
/// xcodebuild set TEST_RUNNER_OPENRAMBLE_RENDER_PAPER_SHOTS to the output
/// directory. No window is ordered on screen.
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
        let sentence = "Can we move dinner to seven? I’ll pick up the bread on my way home."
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
            overlay.size = .normal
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
            for _ in 0..<12_000 where !overlay.hasLingered {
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

            for size in DictationOverlaySize.allCases {
                let overlay = OverlayModel(announcer: FakeAnnouncer())
                overlay.size = size
                func capsule(_ name: String) throws {
                    let view = OverlayView(model: overlay).padding(24).background(Bauspiel.Palette.soft)
                    try render(view, scheme: scheme, url: directory.appending(path: "\(size)-\(name)-\(theme).png"))
                }
                overlay.showSample()
                try capsule("sample")
                overlay.show(.listening, elapsed: 1)
                overlay.updateInputLevel(1)
                try capsule("listening")
                overlay.setHandsFree(finishKey: "Right Command", teaches: true)
                try capsule("hands-free-first")
                overlay.setHandsFree(finishKey: nil)
                overlay.setHandsFree(finishKey: "Right Command")
                try capsule("hands-free")
                overlay.setLivePreview(sentence)
                try capsule("preview")
                overlay.setLivePreview(nil)
                overlay.setHandsFree(finishKey: nil)
                overlay.show(.transcribing, elapsed: 17)
                try capsule("writing")
            }
        }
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
