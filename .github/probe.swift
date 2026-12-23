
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

    /// The share that nothing was drawn on.
    private func holes(_ picture: NSBitmapImageRep) -> Double {
        guard let data = picture.bitmapData else { return -1 }
        var clear = 0, all = 0
        for y in stride(from: 0, to: picture.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: picture.pixelsWide, by: 4) {
                all += 1
                if data[y * picture.bytesPerRow + x * 4 + 3] < 128 { clear += 1 }
            }
        }
        return Double(clear) / Double(max(1, all))
    }

    func testProbeThePictures() async throws {
        try? FileManager.default.createDirectory(atPath: "/tmp/probe-out", withIntermediateDirectories: true)
        let world = try await makeWorld(.ordinary)
        for (name, page) in [("dictionary", WindowPage.dictionary), ("home", .home), ("screen", .recordScreen)] {
            let shown = try await show(world, Look(size: Look.wide, isDark: false))
            let window = shown.probeWindow
            shown.change { $0.go(to: page) }
            try await shown.settle(for: false)
            let content = try XCTUnwrap(window.contentView), frame = content.superview ?? content
            func take(_ what: String) {
                let picture = blankPicture(frame.bounds.size)
                frame.cacheDisplay(in: frame.bounds, to: picture)
                say(String(format: "\(name) \(what): ink %.5f, nothing drawn on %.3f", picture.ink(in: shown.page), holes(picture)))
                keep(picture, "\(name)-\(what)")
            }
            func hiding(_ what: String, _ which: (NSView, NSScrollView) -> Bool) {
                let views = scrolls(in: frame).flatMap { scroll in scroll.subviews.filter { which($0, scroll) } }.filter { !$0.isHidden }
                views.forEach { $0.isHidden = true }
                take(what)
                views.forEach { $0.isHidden = false }
                say("\(name) \(what): hid \(views.map { String(describing: type(of: $0)) })")
            }
            take("0-as-it-is")
            hiding("1-pocket") { view, _ in String(describing: type(of: view)).contains("ScrollPocket") }
            hiding("2-backdrop") { view, _ in String(describing: type(of: view)).contains("Backdrop") }
            hiding("3-all-but-clip") { view, scroll in view !== scroll.contentView }
            take("4-again")
        }
        // The same without the effect at the edge of what scrolls.
        if #available(macOS 26, *) {
            let model = WindowModel(); model.go(to: .dictionary)
            let window = OffstageWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: RambleWindow(state: world.state, window: model).scrollEdgeEffectHidden(true, for: .all))
            window.setContentSize(NSSize(width: 1280, height: 800)); window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000)); window.orderBack(nil)
            try await Task.sleep(for: .seconds(1))
            let content = try XCTUnwrap(window.contentView), frame = content.superview ?? content
            let picture = blankPicture(frame.bounds.size)
            frame.cacheDisplay(in: frame.bounds, to: picture)
            say(String(format: "dictionary 5-no-edge: ink %.5f, nothing drawn on %.3f", picture.ink(in: CGRect(x: 288, y: 56, width: 980, height: 700)), holes(picture)))
            keep(picture, "dictionary-5-no-edge")
            window.close(); window.contentViewController = nil
        }
    }

    func testProbeTheOpening() async throws {
        try? FileManager.default.createDirectory(atPath: "/tmp/probe-out", withIntermediateDirectories: true)
        let look = Look(size: Look.wide, isDark: false)
        let clock = BusyClock(); clock.start(); defer { clock.stop() }
        func open(_ kind: WindowWorld.Kind, _ name: String, sampled: Bool = false) async throws {
            let world = try await makeWorld(kind)
            try await clock.quiet()
            let sample = Process()
            if sampled {
                sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "7", "-mayDie", "-file", "/tmp/probe-out/opening-\(name).txt"]
                try sample.run()
                try await Task.sleep(for: .seconds(1))
            }
            clock.reset()
            let start = CACurrentMediaTime()
            stage = WindowStage(world, look)
            let own = (CACurrentMediaTime() - start) * 1000
            var line = ""
            for _ in 0..<24 {
                try await Task.sleep(for: .milliseconds(250))
                line += String(format: " %.1f:%.0f", CACurrentMediaTime() - start, clock.total * 1000)
            }
            say(String(format: "open \(name): own %.0f ms; seconds:busy\(line)", own))
            if sampled { sample.waitUntilExit() }
            stage?.close()
            try await Task.sleep(for: .milliseconds(500))
        }
        try await open(.ordinary, "14-first")
        try await open(.ordinary, "14-second")
        try await open(.large(500), "500")
        try await open(.large(5_000), "5000-first")
        try await open(.large(5_000), "5000-second")
        try await open(.large(5_000), "5000", sampled: true)
        try await open(.ordinary, "14", sampled: true)
    }
}

private extension WindowStage {
    var probeWindow: NSWindow { window }
}
