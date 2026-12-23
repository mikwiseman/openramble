
// MARK: - Probe, not to be merged

extension WindowPicturesTests {
    private func say(_ text: String) { print("PROBE \(text)"); fflush(stdout) }

    private func keep(_ picture: NSBitmapImageRep?, _ name: String) {
        guard let picture, let data = picture.representation(using: .png, properties: [:]) else { return say("no picture \(name)") }
        try? data.write(to: URL(fileURLWithPath: "/tmp/probe-out/\(name).png"))
    }

    private func blankPicture(_ size: NSSize) -> NSBitmapImageRep {
        let picture = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        picture.size = size
        return picture
    }

    private func tree(_ view: NSView, _ depth: Int = 0) {
        guard depth < 16 else { return }
        let layer = view.layer.map { "layer \(type(of: $0)) contents \($0.contents != nil) subs \($0.sublayers?.count ?? 0) op \($0.opacity)" } ?? "no layer"
        say("\(String(repeating: "  ", count: depth))\(String(describing: type(of: view)).prefix(60)) \(Int(view.frame.minX)) \(Int(view.frame.minY)) \(Int(view.frame.width)) \(Int(view.frame.height)) hidden \(view.isHidden) scroll \(view is NSScrollView) flipped \(view.isFlipped) \(layer)")
        for sub in view.subviews.prefix(12) { tree(sub, depth + 1) }
    }

    private func layers(_ layer: CALayer, _ depth: Int = 0, _ count: inout Int) {
        guard depth < 14, count < 60 else { return }
        count += 1
        say("L\(String(repeating: "  ", count: depth))\(type(of: layer)) \(Int(layer.frame.minX)) \(Int(layer.frame.minY)) \(Int(layer.frame.width)) \(Int(layer.frame.height)) contents \(layer.contents.map { String(describing: type(of: $0)) } ?? "nil") hidden \(layer.isHidden) op \(layer.opacity) mask \(layer.mask != nil) needs \(layer.needsDisplay()) async \(layer.drawsAsynchronously)")
        for sub in (layer.sublayers ?? []).prefix(10) { layers(sub, depth + 1, &count) }
    }

    private func scrolls(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { sub in (sub as? NSScrollView).map { [$0] } ?? scrolls(in: sub) }
    }

    func testProbeThePictures() async throws {
        try? FileManager.default.createDirectory(atPath: "/tmp/probe-out", withIntermediateDirectories: true)
        for onScreen in [false, true] {
            let place = onScreen ? "on" : "off"
            let world = try await makeWorld(.ordinary)
            let shown = try await show(world, Look(size: Look.wide, isDark: false))
            let window = shown.probeWindow
            if onScreen { window.setFrameOrigin(NSPoint(x: 0, y: 0)); window.orderFrontRegardless() }
            for (name, page) in [("dictionary", WindowPage.dictionary), ("settings", .settings), ("home", .home)] {
                shown.change { $0.go(to: page) }
                try await shown.settle(for: false)
                try await Task.sleep(for: .seconds(1))
                let content = try XCTUnwrap(window.contentView), frame = content.superview ?? content
                let key = "\(place)-\(name)"
                func ink(_ picture: NSBitmapImageRep) -> String { String(format: "%.5f", picture.ink(in: shown.page)) }

                let views = blankPicture(frame.bounds.size)
                frame.cacheDisplay(in: frame.bounds, to: views)
                say("\(key) views \(ink(views))"); keep(views, "\(key)-1-views")

                let model = blankPicture(frame.bounds.size)
                frame.layer?.render(in: NSGraphicsContext(bitmapImageRep: model)!.cgContext)
                say("\(key) layers \(ink(model))"); keep(model, "\(key)-2-layers")

                window.displayIfNeeded(); CATransaction.flush()
                let flushed = blankPicture(frame.bounds.size)
                frame.layer?.render(in: NSGraphicsContext(bitmapImageRep: flushed)!.cgContext)
                say("\(key) layers flushed \(ink(flushed))"); keep(flushed, "\(key)-3-flushed")

                let presented = blankPicture(frame.bounds.size)
                frame.layer?.presentation()?.render(in: NSGraphicsContext(bitmapImageRep: presented)!.cgContext)
                say("\(key) presentation \(ink(presented))")

                let now = try shown.picture()
                say("\(key) as the test does it \(ink(now))"); keep(now, "\(key)-4-test")

                for (number, scroll) in scrolls(in: frame).enumerated() {
                    say("\(key) scroll \(number) \(type(of: scroll)) in window \(scroll.convert(scroll.bounds, to: nil)) document \(scroll.documentView.map { "\(type(of: $0)) \($0.frame)" } ?? "none")")
                    guard let document = scroll.documentView, document.bounds.width > 10, document.bounds.height > 10, document.bounds.height < 6000 else { continue }
                    let all = CGRect(origin: .zero, size: document.bounds.size)
                    let one = blankPicture(document.bounds.size)
                    document.cacheDisplay(in: document.bounds, to: one)
                    say(String(format: "\(key) scroll \(number) document views %.5f", one.ink(in: all))); keep(one, "\(key)-5-doc\(number)-views")
                    let two = blankPicture(document.bounds.size)
                    document.layer?.render(in: NSGraphicsContext(bitmapImageRep: two)!.cgContext)
                    say(String(format: "\(key) scroll \(number) document layers %.5f", two.ink(in: all))); keep(two, "\(key)-6-doc\(number)-layers")
                    let three = blankPicture(document.bounds.size)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: three)
                    document.displayIgnoringOpacity(document.bounds, in: NSGraphicsContext.current!)
                    NSGraphicsContext.restoreGraphicsState()
                    say(String(format: "\(key) scroll \(number) document ignoring opacity %.5f", three.ink(in: all)))
                    if name == "dictionary" {
                        say("\(key) tree of scroll \(number)"); tree(scroll)
                        var count = 0
                        if let layer = scroll.layer { layers(layer, 0, &count) }
                    }
                }
                let shot = Process()
                shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", "/tmp/probe-out/\(key)-7-screen.png"]
                try shot.run(); shot.waitUntilExit()
                let file = NSBitmapImageRep.imageReps(withContentsOfFile: "/tmp/probe-out/\(key)-7-screen.png")?.first
                say("\(key) screencapture \(shot.terminationStatus) \(file.map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "none")")
            }
        }
    }

    func testProbeTheOpening() async throws {
        let look = Look(size: Look.wide, isDark: false)
        let clock = BusyClock(); clock.start(); defer { clock.stop() }
        func open(_ kind: WindowWorld.Kind, _ name: String, _ page: WindowPage = .home) async throws {
            let world = try await makeWorld(kind)
            try await clock.quiet(); clock.reset()
            let start = CACurrentMediaTime()
            stage = WindowStage(world, look)
            let own = (CACurrentMediaTime() - start) * 1000
            // One call gives up after four seconds.
            var before = -1.0
            while before != clock.total, clock.total < 60 { before = clock.total; try await clock.quiet() }
            say(String(format: "open \(name): own %.0f ms, busy %.0f ms", own, clock.total * 1000))
            stage?.close()
        }
        try await open(.ordinary, "ordinary, first")
        try await open(.ordinary, "ordinary, second")
        try await open(.large(500), "500")
        try await open(.large(5_000), "5000, first")
        try await open(.large(5_000), "5000, second")
        say("sampling")
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "8", "-mayDie", "-file", "/tmp/probe-out/opening.txt"]
        try sample.run()
        try await Task.sleep(for: .seconds(1))
        try await open(.large(5_000), "5000, sampled")
        sample.waitUntilExit()
    }
}

private extension WindowStage {
    var probeWindow: NSWindow { window }
}
