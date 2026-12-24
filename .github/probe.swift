
/// Pictures of the real window, in every size.
@MainActor
final class ProbeSizesTests: XCTestCase {
    private var folder: URL? { ProcessInfo.processInfo.environment["PROBE"].map { URL(fileURLWithPath: $0) } }

    /// A voice made up of syllables, from 0 to 1.
    private func voice(_ time: Double) -> Double {
        let word = 0.5 + 0.5 * sin(time * 5.3 + sin(time * 1.7) * 2)
        return 0.14 + 0.62 * word * (0.55 + 0.45 * sin(time * 23))
    }

    private func save(_ view: some View, _ name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let size = host.bounds.size
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 3), pixelsHigh: Int(size.height * 3), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: XCTUnwrap(folder).appending(path: "\(name).png"))
        print("PROBE \(name) \(size)")
    }

    func testDrawn() throws {
        guard folder != nil else { return }
        L10n.shared.language = .english
        for dark in [false, true] {
            for size in DictationOverlaySize.allCases {
                let field = size.reeds
                func picture(_ name: String, _ seconds: Double, _ act: (OverlayModel) -> Void) throws {
                    let model = OverlayModel(announcer: FakeAnnouncer(), titleDelay: .milliseconds(1))
                    model.size = size
                    act(model)
                    let now = CACurrentMediaTime()
                    func grow(_ phase: ReedField.Phase, from: Double, to: Double) {
                        model.reeds.turn(to: phase)
                        for time in stride(from: from, to: to, by: 1.0 / 60) {
                            if phase == .listening { model.reeds.level = model.isSample ? 0 : voice(time) }
                            model.reeds.move(
                                width: field.size.width / field.zoom, height: field.size.height / field.zoom, at: now - to + time)
                        }
                    }
                    if model.content.reeds == .writing { grow(.listening, from: 0, to: 2) }
                    if model.content.reeds == .writing {
                        model.reeds.turn(to: .writing)
                        for step in 0..<40 {
                            model.reeds.move(
                                width: field.size.width / field.zoom, height: field.size.height / field.zoom, at: now + Double(step) / 60)
                        }
                    } else if model.content.reeds != .resting {
                        grow(.listening, from: 0, to: seconds)
                    }
                    model.updateInputLevel(0.2)
                    let ground = dark ? Color(red: 0.09, green: 0.09, blue: 0.1) : Color(red: 0.93, green: 0.93, blue: 0.94)
                    try save(OverlayView(model: model).padding(24).background(ground), "drawn-\(size)-\(name)-\(dark ? "dark" : "light")", dark: dark)
                }
                try picture("sample", 2) { $0.showSample() }
                try picture("listening", 2.6) { $0.show(.listening, elapsed: 3) }
                try picture("minute", 3.1) { $0.show(.listening, elapsed: 72) }
                try picture("handsfree", 2.2) { $0.show(.listening, elapsed: 3); $0.setHandsFree(finishKey: "Right Command") }
                try picture("paused", 2.2) { $0.show(.listening, elapsed: 3); $0.setHandsFree(finishKey: "Right Command"); $0.setRamblePaused(true) }
                try picture("live", 2.6) { $0.show(.listening, elapsed: 3); $0.setLivePreview("Let’s meet on Wednesday at ten, and bring the printed contract along with") }
                try picture("writing", 2) { $0.show(.transcribing, elapsed: 3) }
                try picture("notice", 0) { $0.showNotice(DictationNotice(kind: .warning, message: "Another voice")) }
            }
        }
    }

    /// The window itself, over a page of text, as macOS puts it on the screen.
    func testOnTheScreen() async throws {
        guard let folder else { return }
        L10n.shared.language = .english
        let screen = try XCTUnwrap(NSScreen.main)
        print("PROBE screen \(screen.frame) \(screen.backingScaleFactor)")
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let page = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            page.isReleasedWhenClosed = false
            page.level = .floating
            page.contentView = NSHostingView(rootView: Text(String(repeating: "Dear Nora, the garden is ready for the winter and the boat is out of the water. ", count: 40))
                .font(.system(size: 17)).lineSpacing(9).padding(60).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(dark ? Color(white: 0.13) : .white).environment(\.colorScheme, dark ? .dark : .light))
            page.orderFrontRegardless()
            for size in DictationOverlaySize.allCases {
                let overlay = DictationOverlay(announcer: FakeAnnouncer())
                overlay.placement = .bottom
                overlay.size = size
                func shoot(_ name: String) throws {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    let y = Int(screen.frame.height) - 260
                    task.arguments = ["-x", "-R", "\(Int(screen.frame.midX) - 260),\(y),520,260", folder.appending(path: "screen-\(size)-\(name)-\(dark ? "dark" : "light").png").path]
                    try task.run()
                    task.waitUntilExit()
                    print("PROBE screen \(size) \(name) \(task.terminationStatus)")
                }
                func speak(_ seconds: Double) async throws {
                    for step in 0..<Int(seconds * 15) {
                        // `updateInputLevel` takes the highest sample; -50...-15 dB is 0...1.
                        let decibels = voice(Double(step) / 15) * 35 - 50 + 11.4
                        overlay.updateInputLevel(Float(pow(10, decibels / 20)))
                        try await Task.sleep(for: .milliseconds(66))
                    }
                }
                overlay.showSample()
                try await Task.sleep(for: .milliseconds(1200))
                try shoot("sample")
                await overlay.present(.listening, elapsed: 0)
                try await speak(2.4)
                try shoot("listening")
                overlay.setHandsFree(finishKey: "Right Command")
                try await speak(1.2)
                try shoot("handsfree")
                overlay.setHandsFree(finishKey: nil)
                overlay.setLivePreview("Let’s meet on Wednesday at ten, and bring the printed contract along with")
                try await speak(1.2)
                try shoot("live")
                overlay.setLivePreview(nil)
                await overlay.present(.transcribing, elapsed: 4)
                try await Task.sleep(for: .milliseconds(1000))
                try shoot("writing")
                await overlay.presentNotice(DictationNotice(kind: .warning, message: "Another voice"))
                try await Task.sleep(for: .milliseconds(500))
                try shoot("notice")
                await overlay.present(.listening, elapsed: 0)
                await overlay.dismiss()
                try await Task.sleep(for: .milliseconds(200))
            }
            page.close()
        }
        NSApplication.shared.appearance = nil
    }
}
