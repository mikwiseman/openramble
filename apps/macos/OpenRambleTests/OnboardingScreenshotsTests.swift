import AppKit
import DictationCore
import SwiftUI
import XCTest

/// Strictly offscreen visual verification of:
/// 1. First-Start Live "Try dictation" beat (`WelcomePage` in `.tryIt`)
/// 2. Versioned What's New Sheet (`WhatsNewSheet`, all cards + expanded dry-run)
/// 3. Calm What's New Home card (`WhatsNewCard`)
///
/// Renders ALL combinations of English, Russian, and Hebrew × Light and Dark
/// using offscreen borderless `NSWindow` + `NSHostingView` + `NSBitmapImageRep`
/// (NEVER ordered onto the screen, NEVER activates, NEVER steals focus).
@MainActor
final class OnboardingScreenshotsTests: XCTestCase {
    private var language = AppLanguage.english

    private var outputFolder: URL? {
        let env = ProcessInfo.processInfo.environment
        let raw = env["RAMBLE_ONBOARDING_SHOTS"] ?? env["TEST_RUNNER_RAMBLE_ONBOARDING_SHOTS"]
        guard let raw, !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
        if let folder = outputFolder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDown() async throws {
        L10n.shared.language = language
    }

    func testRenderOnboardingTryItAndWhatsNewAcrossLanguagesAndAppearances() async throws {
        let languages: [(AppLanguage, String)] = [
            (.english, "Hello Ramble, this is my first sentence."),
            (.russian, "Привет, Ramble, это моя первая фраза."),
            (.hebrew, "שלום Ramble, זה המשפט הראשון שלי."),
        ]

        // Fresh-install world (onboardingCompleted == false) for First-Start Live Try-It.
        let freshWorld = try await WindowWorld(.firstDay)
        defer { freshWorld.close() }
        freshWorld.harness.defaults.set(false, forKey: AppState.onboardingCompletedKey)

        // Returning-user world for What's New Sheet & Home card.
        let returningWorld = try await WindowWorld(.firstDay)
        defer { returningWorld.close() }
        returningWorld.state.finishOnboarding()
        XCTAssertTrue(returningWorld.state.isPastTheFirstRun())

        for (lang, sampleSentence) in languages {
            L10n.shared.language = lang
            for isDark in [false, true] {
                let mode = isDark ? "dark" : "light"

                // 1. First-Start Live "Try dictation" beat (880 x 640 offscreen).
                let welcomeModel = WindowModel()
                welcomeModel.go(to: .welcome)
                welcomeModel.welcomeStage = .tryIt
                welcomeModel.welcomeTrialText = sampleSentence
                let tryItRoot = WelcomePage(state: freshWorld.state, window: welcomeModel)
                    .frame(width: 880, height: 640)
                    .background(Bauspiel.Palette.sheet)
                    .environment(\.colorScheme, isDark ? .dark : .light)
                    .followingInterfaceLanguage()
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }

                let tryItImage = try await renderOffscreen(
                    tryItRoot,
                    size: NSSize(width: 880, height: 640),
                    isDark: isDark
                )
                XCTAssertGreaterThan(inkFraction(in: tryItImage), 0.005, "try-it-\(lang.rawValue)-\(mode) looks blank")
                try save(tryItImage, named: "try-it-\(lang.rawValue)-\(mode).png")

                // 2. Versioned What's New Sheet (all hardware-filtered release cards cleanly in view).
                let sheetModel = WindowModel()
                let sheetRoot = WhatsNewSheet(
                    state: returningWorld.state,
                    window: sheetModel
                )
                // Over a window the system gives a sheet its ground.
                .background(Bauspiel.Palette.sheet)
                .environment(\.colorScheme, isDark ? .dark : .light)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }

                let sheetImage = try await renderOffscreenSheet(sheetRoot, width: 580, isDark: isDark)
                XCTAssertGreaterThan(inkFraction(in: sheetImage), 0.01, "whats-new-\(lang.rawValue)-\(mode) looks blank")
                try save(sheetImage, named: "whats-new-\(lang.rawValue)-\(mode).png")

                // 3. What's New Sheet with Voice Note vs Meeting dry-run expanded (verifying no clipping).
                let dryRunRoot = WhatsNewSheet(
                    state: returningWorld.state,
                    window: sheetModel,
                    initialExpandedDemo: .voiceNoteVsMeeting,
                    initialDryRunMode: .voiceNote
                )
                .background(Bauspiel.Palette.sheet)
                .environment(\.colorScheme, isDark ? .dark : .light)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }

                let dryRunImage = try await renderOffscreenSheet(dryRunRoot, width: 580, isDark: isDark, maxHeight: 740)
                XCTAssertGreaterThan(inkFraction(in: dryRunImage), 0.01, "whats-new-dryrun-\(lang.rawValue)-\(mode) looks blank")
                try save(dryRunImage, named: "whats-new-dryrun-\(lang.rawValue)-\(mode).png")

                // 4. Calm What's New Home card (668 wide).
                returningWorld.state.showsWhatsNewCard = true
                let cardRoot = VStack(alignment: .leading, spacing: 0) {
                    WhatsNewCard(state: returningWorld.state, window: sheetModel)
                }
                .padding(24)
                .frame(width: 668, alignment: .leading)
                .background(Bauspiel.Palette.sheet)
                .environment(\.colorScheme, isDark ? .dark : .light)
                .followingInterfaceLanguage()
                .transaction { $0.animation = nil; $0.disablesAnimations = true }

                let cardImage = try await renderOffscreenSheet(cardRoot, width: 668, isDark: isDark)
                XCTAssertGreaterThan(inkFraction(in: cardImage), 0.01, "whats-new-card-\(lang.rawValue)-\(mode) looks blank")
                try save(cardImage, named: "whats-new-card-\(lang.rawValue)-\(mode).png")
            }
        }
    }

    // MARK: - Strictly offscreen rendering (zero visible window popups)

    private func renderOffscreen<Content: View>(
        _ content: Content,
        size: NSSize,
        isDark: Bool
    ) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content.environment(\._accessibilityReduceTransparency, true))
        let window = NeverVisibleWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        // Let QuietReeds settle without ever ordering the window onto screen.
        for _ in 0..<8 {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            try await Task.sleep(for: .milliseconds(35))
            host.layoutSubtreeIfNeeded()
        }
        return try snapshot(host, scale: 2)
    }

    private func renderOffscreenSheet<Content: View>(
        _ content: Content,
        width: CGFloat,
        isDark: Bool,
        maxHeight: CGFloat = 680
    ) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content.environment(\._accessibilityReduceTransparency, true))
        let window = NeverVisibleWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: width, height: maxHeight)),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentView = host
        // Allow onGeometryChange to report measured card height and re-layout.
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            let fitting = host.fittingSize
            let resolvedHeight = max(180, min(maxHeight, fitting.height))
            let size = NSSize(width: width, height: resolvedHeight)
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            try await Task.sleep(for: .milliseconds(50))
        }
        host.layoutSubtreeIfNeeded()
        return try snapshot(host, scale: 2)
    }

    private func snapshot(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((size.width * scale).rounded())),
            pixelsHigh: max(1, Int((size.height * scale).rounded())),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = size
        // Hide macOS <27 NSScrollPocket overlays that otherwise blank ScrollViews offscreen.
        let pockets = allSubviews(in: view).filter { String(describing: type(of: $0)) == "NSScrollPocket" }
        pockets.forEach { $0.isHidden = true }
        defer { pockets.forEach { $0.isHidden = false } }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + allSubviews(in: $0) }
    }

    private func save(_ rep: NSBitmapImageRep, named fileName: String) throws {
        guard let folder = outputFolder else { return }
        let data = try XCTUnwrap((rep.retagging(with: .sRGB) ?? rep).representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: fileName))
    }

    private func inkFraction(in rep: NSBitmapImageRep) -> Double {
        guard let data = rep.bitmapData, rep.samplesPerPixel == 4, rep.bitsPerSample == 8 else { return 0 }
        var counts = [Int](repeating: 0, count: 1 << 15)
        var total = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            var px = data + y * rep.bytesPerRow
            for _ in stride(from: 0, to: rep.pixelsWide, by: 2) {
                let r = Int(px[0] >> 3), g = Int(px[1] >> 3), b = Int(px[2] >> 3)
                counts[r << 10 | g << 5 | b] += 1
                total += 1
                px += 8
            }
        }
        return total == 0 ? 0 : 1 - Double(counts.max() ?? 0) / Double(total)
    }
}

private final class NeverVisibleWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var occlusionState: NSWindow.OcclusionState { .visible }
}
