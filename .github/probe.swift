
// MARK: - Probe, not to be merged

extension WindowPicturesTests {
    private func say(_ text: String) { print("PROBE \(text)"); fflush(stdout) }

    func testProbeTheOpening() async throws {
        guard ProcessInfo.processInfo.environment["PROBE"] != nil else { throw XCTSkip("a probe") }
        try? FileManager.default.createDirectory(atPath: "/tmp/probe-out", withIntermediateDirectories: true)
        say("reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), transparency \(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)")
        let look = Look(size: Look.wide, isDark: false)
        let clock = BusyClock(); clock.start(); defer { clock.stop() }
        func open(_ world: WindowWorld, _ name: String) async throws {
            try await clock.quiet(); clock.reset()
            let start = CACurrentMediaTime()
            stage = WindowStage(world, look)
            let own = (CACurrentMediaTime() - start) * 1000
            try await clock.quiet()
            say(String(format: "open \(name): own %.0f ms, all %.0f ms", own, clock.total * 1000))
            stage?.close()
            try await Task.sleep(for: .milliseconds(300))
        }
        let few = try await makeWorld(.ordinary), many = try await makeWorld(.large(5_000))
        say("parts of 5,000: \(ListIndex.contents(dictations: many.state.history, recordings: many.state.recordings).parts.count)")
        for turn in 1...2 { try await open(few, "14, \(turn)") }
        for turn in 1...2 { try await open(many, "5000 as it is, \(turn)") }
        for again in [true, false] {
            ListModel.sortsAgain = again
            for turn in 1...2 {
                let list = ListModel()
                list.sort(many.state, WindowModel())
                ListModel.ready = list
                try await open(many, "5000 sorted before, \(again ? "and once more in onAppear" : "and not again"), \(turn)")
                ListModel.ready = nil
            }
        }
        ListModel.sortsAgain = true
        for (name, isReady) in [("as-it-is", false), ("sorted-before", true)] {
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "30", "5", "-mayDie", "-file", "/tmp/probe-out/opening-\(name).txt"]
            try sample.run()
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 45 {
                if isReady {
                    let list = ListModel()
                    list.sort(many.state, WindowModel())
                    ListModel.ready = list
                }
                stage = WindowStage(many, look)
                try await Task.sleep(for: .milliseconds(100))
                stage?.close()
            }
            ListModel.ready = nil
            for _ in 0..<600 where sample.isRunning { try await Task.sleep(for: .milliseconds(100)) }
            say("sampled \(name)")
        }
    }
}
