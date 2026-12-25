
// MARK: - Probe, not to be merged

extension GamePageWiringTests {
    func testProbePictures() async throws {
        let folder = URL(fileURLWithPath: "/tmp/probe-out", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let appHarness = try AppHarness()
        harness = appHarness
        try appHarness.installModelMarker()
        try appHarness.installDiarizationModelMarker()
        let state = appHarness.makeState()
        await state.refreshModelState()
        installReadyVoice(on: state)

        func shoot(_ name: String, dark: Bool, _ view: some View) async throws {
            window?.close()
            let host = show(view.environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.titleVisibility = .hidden
            host.titlebarAppearsTransparent = true
            try await Task.sleep(for: .seconds(1))
            let content = try XCTUnwrap(host.contentView)
            let picture = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(content.bounds.width * 2), pixelsHigh: Int(content.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            picture.size = content.bounds.size
            // Before macOS 27 these wipe every scrolled page out of such a picture.
            func edges(in view: NSView) -> [NSView] {
                view.subviews.flatMap { edges(in: $0) } + (String(describing: type(of: view)) == "NSScrollPocket" ? [view] : [])
            }
            edges(in: content).forEach { $0.isHidden = true }
            content.cacheDisplay(in: content.bounds, to: picture)
            // The field has a layer of its own, which such a picture leaves out.
            // So it is drawn by itself, until it has grown, and laid on top.
            func fields(in view: NSView) -> [FieldLayer] {
                view.subviews.flatMap { fields(in: $0) } + ([view as? FieldLayer].compactMap { $0 })
            }
            func drawn(_ field: NSView) throws -> NSBitmapImageRep {
                let reeds = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(field.bounds.width * 2), pixelsHigh: Int(field.bounds.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                reeds.size = field.bounds.size
                field.cacheDisplay(in: field.bounds, to: reeds)
                return reeds
            }
            for field in fields(in: content) {
                for _ in 0..<45 {
                    _ = try drawn(field)
                    try await Task.sleep(for: .milliseconds(100))
                }
                let reeds = try drawn(field)
                var place = content.convert(field.bounds, from: field)
                if content.isFlipped { place.origin.y = content.bounds.height - place.maxY }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
                reeds.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                print("PROBE field \(place)")
            }
            try picture.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            print("PROBE \(name) \(content.bounds.size)")
        }

        for (language, short) in [(AppLanguage.english, "en"), (.russian, "ru")] {
            L10n.shared.language = language
            for dark in [false, true] {
                let model = WindowModel()
                model.go(to: .game)
                try await shoot("front-\(short)-\(dark ? "dark" : "light")", dark: dark, RambleWindow(state: state, window: model))
            }
        }
        L10n.shared.language = .english
        let story = try XCTUnwrap(gameStories(language: "en").first)
        func line(_ page: Int, _ guests: [FfiGuest], lost: Bool = false) -> FfiGameLine {
            let count = story.pages[page].split(separator: " ").count
            return FfiGameLine(
                verdict: lost ? .lost : .through, height: 0.35 + 0.08 * Double((page * 5) % 8), guests: guests,
                understood: (0..<count).map { !lost || $0 % 3 == 0 }
            )
        }
        let lines = story.pages.indices.map { page -> FfiGameLine in
            if page < 2 { return line(page, []) }
            if page < 5 { return line(page, [.radio]) }
            if page < 8 { return line(page, [.radio, .cafe]) }
            return line(page, [.radio, .goose], lost: page == 9)
        }
        let of = UInt32(story.pages.count)
        let last = story.pages.count - 1
        let scenes: [(String, FfiGameView, FfiGameOutcome?)] = [
            ("1-page", makeView(scene: .page, page: 1, of: of, inked: 5, lines: Array(lines.prefix(1))), nil),
            ("2-comes-radio", makeView(scene: .comes(guest: .radio, beaten: .quiet), page: 2, of: of, guests: [.radio], isNoisy: true, lines: Array(lines.prefix(2))), nil),
            ("3-page-radio", makeView(scene: .page, page: 3, of: of, guests: [.radio], isNoisy: true, inked: 4, lines: Array(lines.prefix(3))), nil),
            ("4-page-goose", makeView(scene: .page, page: UInt32(last - 1), of: of, guests: [.radio, .cafe, .neighbours, .band, .goose], isNoisy: true, inked: 6, lines: Array(lines.prefix(last - 1))), nil),
            ("5-paused", makeView(scene: .paused, page: 3, of: of, guests: [.radio], lines: Array(lines.prefix(3))), nil),
            ("6-over", makeView(scene: .over, page: UInt32(last), of: of, lines: lines), FfiGameOutcome(
                understood: 104, words: 118, unwritten: 0, beaten: [.radio, .cafe, .goose]
            )),
        ]
        for (name, view, outcome) in scenes {
            for dark in name.hasPrefix("4") ? [false, true] : [false] {
                let runner = ObservableFakeGame(stories: gameStories(language: "en"))
                runner.view = view
                runner.outcome = outcome
                runner.gooseAnswer = GooseTexts(
                    withVoice: story.pages[last], without: "This is the evening news with the honk honk weather."
                )
                try await shoot("\(name)\(dark ? "-dark" : "")", dark: dark, GamePageHost(runner: runner).background(Bauspiel.Palette.sheet))
            }
        }
    }
}
