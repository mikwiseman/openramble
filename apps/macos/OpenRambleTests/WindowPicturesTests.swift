import AppKit
import DictationCore
import QuartzCore
import SwiftUI
import XCTest

/// Every page of the one window, shown with a made-up library: something is on
/// it, it stays inside the window, and with 5,000 dictations it still comes at
/// once.
///
/// `scripts/window-pictures.sh <folder>` runs only this class and keeps a
/// picture of every page, to be laid beside the design. The folder arrives in
/// RAMBLE_WINDOW_PICTURES (with xcodebuild, TEST_RUNNER_RAMBLE_WINDOW_PICTURES).
/// Without it no picture is written and the pages are checked all the same.
///
/// The window is a real one, far outside the screen: it never comes to the front
/// and never takes the keyboard.
@MainActor
final class WindowPicturesTests: XCTestCase {
    /// How long the main thread may work before a page stands, in milliseconds.
    /// Far more than it should need: a busy build machine is not a broken page.
    private enum Limit {
        static let page = 2_500.0
        static let nextDictation = 600.0
    }

    private var worlds: [WindowWorld] = []
    /// One window at a time: two of them would share the search and the page of
    /// a recording that runs.
    private var stage: WindowStage?
    private var language = AppLanguage.english

    private var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        let path = environment["RAMBLE_WINDOW_PICTURES"] ?? environment["TEST_RUNNER_RAMBLE_WINDOW_PICTURES"]
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    override func tearDown() async throws {
        stage?.close()
        stage = nil
        worlds.forEach { $0.close() }
        worlds = []
        L10n.shared.language = language
    }

    // MARK: - The pages

    /// The world is what the pages below rely on.
    func testTheMadeUpWorldIsWhole() async throws {
        let state = try await makeWorld(.ordinary).state
        XCTAssertEqual(state.history.count, 14)
        XCTAssertEqual(state.history.filter(\.isKept).count, 1)
        XCTAssertEqual(Set(state.history.map { Calendar.current.startOfDay(for: $0.date) }).count, 3)
        XCTAssertEqual(state.recordings.map(\.id), [WindowWorld.Said.shop.id, WindowWorld.Said.talk.id])
        XCTAssertEqual(state.momentFlags(for: WindowWorld.Said.shop.id).count, 2)
        XCTAssertEqual(state.replacements.count, 9)
        XCTAssertEqual(state.snippets.count, 1)
        XCTAssertTrue(state.isVoiceLockActive)
        let numbers = RambleNumbers(state.rambleStats)
        XCTAssertEqual(numbers.words, 12_480)
        XCTAssertEqual(numbers.days.count, 56)
        XCTAssertEqual(numbers.daysInARow, 12)
    }

    func testSendItWithAndWithoutTerminals() async throws {
        let world = try await makeWorld(.ordinary)
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            let name = "send-it-\(language.rawValue)"
            world.state.sendItPolicy = SendItTargetPolicy()
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .german || language == .hebrew))
            stage.change { $0.openSettings(.dictation, at: .sendIt) }
            try await stage.settle(for: false)
            // Exclude the 1.2 s location highlight from before/after comparisons.
            try await Task.sleep(for: .milliseconds(1_250))
            try await see("\(name)-terminals", on: stage)
            let enabled = try stage.picture()
            world.state.binding(\.sendItPolicy.allowAllTerminals).wrappedValue = false
            try await see("\(name)-off", on: stage)
            let off = try stage.picture()
            XCTAssertFalse(off.isSame(as: enabled, in: stage.page), "\(name) still shows terminals")
            world.state.setSendItEnabled(true, forBundleIdentifier: "com.openai.chat")
            world.state.setSendItEnabled(true, forBundleIdentifier: "com.tinyspeck.slackmacgap")
            try await see("\(name)-apps", on: stage)
            XCTAssertFalse(try stage.picture().isSame(as: off, in: stage.page), "\(name) still shows Off")
        }
    }

    func testEveryPage() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            if !look.isNarrow {
                // The line of a voice comes a moment after its row.
                for said in [WindowWorld.Said.calm, .dinner, .shop] {
                    try await wait("the line of \(said)") { VoiceWinds.shared.known(said.id) != nil }
                }
            }
            try await see("home", on: stage)
            try await see("dictation", on: stage) { $0.open(WindowWorld.Said.calm.id) }
            try await see("dictation-short", on: stage) { $0.open(WindowWorld.Said.dinner.id) }
            try await see("recording", on: stage) { $0.open(WindowWorld.Said.shop.id) }
            try await see("recording-one-voice", on: stage) { $0.open(WindowWorld.Said.talk.id) }
            try await see("chosen", on: stage) {
                $0.go(to: .said([WindowWorld.Said.calm.id, WindowWorld.Said.dinner.id, WindowWorld.Said.shop.id]))
            }
            try await see("dictionary", on: stage) { $0.go(to: .dictionary) }
            for (index, group) in SettingsGroup.allCases.enumerated() {
                try await see("settings-\(index + 1)", on: stage) { $0.openSettings(group) }
            }
            try await see("screen", on: stage) { $0.go(to: .recordScreen) }
            try await see("voice", on: stage) { $0.go(to: .teachVoice) }
            stage.change { $0.leave() }

            // The list the other way round: gone where it was, and here where
            // there was no room for it.
            let hidden = !look.isNarrow
            try await see(look.isNarrow ? "home-list" : "home-folded", on: stage) {
                $0.go(to: .home)
                $0.isListHidden = hidden
            }
            try await see(look.isNarrow ? "dictation-list" : "dictation-folded", on: stage) {
                $0.open(WindowWorld.Said.calm.id)
                $0.isListHidden = hidden
            }
            stage.change { $0.isListHidden = nil }

            world.state.coverHistoryText = true
            try await see("covered", on: stage) { $0.open(WindowWorld.Said.calm.id) }
            world.state.coverHistoryText = false
        }
    }

    /// The voice is known, and the café shows what it is good for: when others
    /// would have been written instead, and when nothing would.
    func testTheCafeAfterTheLesson() async throws {
        let world = try await makeWorld(.ordinary)
        let own = ReadLine.readAloudLines.prefix(2).joined(separator: " ")
        let everybody = "There was nothing so very remarkable. \(own) She thought it over afterwards."
        for look in looks {
            let stage = try await show(world, look)
            for (name, without) in [("voice-cafe", everybody), ("voice-cafe-nothing", "")] {
                stage.change { $0.go(to: .home) }
                try await stage.settle(for: false)
                try await see(name, on: stage) {
                    $0.go(to: .teachVoice)
                    world.state.voiceLockTeachingState = .completed
                    world.state.cafeVisit = CafeVisit(withVoice: own, without: without, sound: [])
                }
            }
        }
    }

    func testSearch() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            // Some of what was said, a setting, and nothing at all.
            for (name, query, isFound) in [("search", "window", true), ("search-nothing", "zeppelin", false)] {
                stage.change {
                    $0.isListHidden = false
                    $0.search.query = query
                }
                try await wait("results for a search") { stage.model.search.results != nil }
                XCTAssertEqual(stage.model.search.results?.isEmpty, !isFound, name)
                try await see(name, on: stage)
                stage.change { $0.search.query = "" }
                try await wait("no search") { stage.model.search.results == nil }
            }
        }
    }

    /// The words of a recording, what they come to, and the moments that were
    /// marked in it.
    func testTheTabsOfARecording() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            stage.change { $0.open(WindowWorld.Said.shop.id) }
            try await stage.settle(for: folder != nil)
            var last = try stage.picture()
            for (name, tab) in [("recording-summary", RecordingTab.summary), ("recording-moments", .moments)] {
                try await see(name, on: stage) { $0.recordingTab = tab }
                let picture = try stage.picture()
                XCTAssertFalse(picture.isSame(as: last, in: stage.page), "\(name): the page stayed as it was")
                last = picture
            }
            // Another page opens with its words.
            stage.change { $0.open(WindowWorld.Said.talk.id) }
            XCTAssertEqual(stage.model.recordingTab, .said)
        }
    }

    /// Nothing was read aloud: the page opens, finds one voice in the
    /// dictations, and says where it is from.
    func testAVoiceFromTheDictations() async throws {
        let world = try await makeWorld(.ordinary)
        world.state.voiceOfSound = { _ in [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension) }
        for look in looks {
            world.state.resetVoiceLockProfile()
            let stage = try await show(world, look)
            stage.change { $0.go(to: .teachVoice) }
            // Fourteen sounds are looked through: seconds on a slow build machine.
            try await wait("the voice of the dictations", seconds: 60) { world.state.isVoiceFromDictations }
            try await see("voice-from-dictations", on: stage)
            XCTAssertTrue(world.state.isVoiceLockActive)
        }
    }

    /// The picture of a year with something said on most of its days.
    func testTheYear() async throws {
        let world = try await makeWorld(.wholeYear)
        for look in looks {
            let stage = try await show(world, look)
            stage.change { $0.go(to: .year) }
            // It is written in front of the person, longer than a page needs to
            // stand.
            try await stage.settle(for: folder != nil)
            try await see("year", on: stage)
        }
    }

    func testHomeWithWordsThatDidNotLand() async throws {
        let world = try await makeWorld(.ordinary)
        try await world.dictateIntoAClosedWindow()
        XCTAssertNotNil(world.state.waitingWords)
        for look in looks { try await see("home-needs", on: show(world, look)) }
    }

    func testTeachingAnotherRead() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await WindowWorld(.firstDay, recognizer: ReadinessControlledRecognizer())
            worlds.append(world)
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .russian))
            try await see("read-again-\(language.rawValue)", on: stage) {
                $0.go(to: .teachVoice)
                world.state.voiceLockTeachingState = .listening(
                    enrolledSeconds: 3, requiredSeconds: 12, level: 0.4, promptIndex: 1, feedback: .tooNoisy
                )
            }
        }
    }

    func testHandsFreeInSettings() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await WindowWorld(.firstDay, recognizer: ReadinessControlledRecognizer())
            worlds.append(world)
            world.state.hotkey = .rightOption
            let look = Look(size: Look.narrow, isDark: language == .russian)
            let stage = try await show(world, look)
            let name = "hands-\(language.rawValue)"
            try await see("\(name)-key", on: stage) { $0.openSettings(.dictation) }
            if language == .english {
                world.state.hotkey = .fn
                try await see("\(name)-warning", on: stage)
                world.state.hotkey = .rightOption
            }
            world.state.handsFreeEnd = .thirty
            try await see("\(name)-pause", on: stage) { $0.openSettings(.dictation, at: .handsFreeEnd) }
        }
    }

    func testReturningHomeExamples() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await WindowWorld(.firstDay, recognizer: ReadinessControlledRecognizer())
            worlds.append(world)
            let state = world.state
            state.isHistoryInFront = { true }
            world.harness.permissions.accessibilityGranted = false
            state.refreshPermissions()
            XCTAssertTrue(state.isPastTheFirstRun())
            let look = Look(size: Look.narrow, isDark: language == .hebrew)
            let stage = try await show(world, look)
            let name = "example-\(language.rawValue)"
            try await wait("the Record example") { state.homeExample == .recording }
            try await see("\(name)-record", on: stage)
            XCTAssertFalse(state.accessibilityGranted)
            XCTAssertTrue(state.revisitHomeExample(.voice))
            try await see("\(name)-voice", on: stage)
            world.harness.permissions.accessibilityGranted = true
            state.refreshPermissions()
            try await see("\(name)-ready", on: stage)
            XCTAssertEqual(state.homeExample, .voice)
            XCTAssertEqual(state.meetingState, .idle)
            XCTAssertFalse(state.voiceLockEnabled)
            state.quietHomeExample()
            try await see("\(name)-dismissed", on: stage)
        }
    }

    func testRecordingExampleCanReachWhoIsHeardWithoutTyping() async throws {
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            world.harness.permissions.accessibilityGranted = false
            let state = world.state
            state.refreshPermissions()
            XCTAssertFalse(state.accessibilityGranted)
            XCTAssertTrue(state.isVoiceLockActive)
            let stage = try await show(world, Look(size: Look.narrow, isDark: false))
            XCTAssertTrue(state.revisitHomeExample(.recording))
            try await see("example-\(language.rawValue)-group", on: stage)
            let example = try XCTUnwrap(state.homeExample)
            XCTAssertEqual(example, .recording)
            XCTAssertNil(example.speakerSettings(onlyMe: false))
            let action = try XCTUnwrap(example.speakerSettings(onlyMe: state.isVoiceLockActive))
            XCTAssertEqual(action, .setting(.whoIsHeard))
            try await see("example-\(language.rawValue)-speakers", on: stage) { window in
                window.carryOut(action)
                // Settings consumes the request when it highlights the row.
                XCTAssertEqual(window.pointedSetting, .whoIsHeard)
            }
            XCTAssertEqual(stage.model.page, .settings)
            XCTAssertEqual(stage.model.settingsGroup, .dictation)
            XCTAssertNil(stage.model.pointedSetting)
            XCTAssertTrue(state.isVoiceLockActive)
            XCTAssertEqual(state.meetingState, .idle)
        }
    }

    func testTheFirstDay() async throws {
        let world = try await makeWorld(.firstDay)
        for look in looks {
            let stage = try await show(world, look)
            try await see("home-first-day", on: stage)
            try await see("dictionary-empty", on: stage) { $0.go(to: .dictionary) }
        }
    }

    func testWelcome() async throws {
        let world = try await makeWorld(.firstRun)
        for look in looks {
            let stage = try await show(world, look)
            try await see("welcome", on: stage) { $0.go(to: .welcome) }
        }
        // The same page for a person who asks how Ramble works.
        let known = try await makeWorld(.ordinary)
        known.state.startOnboardingReplay()
        let stage = try await show(known, looks[0])
        try await see("welcome-again", on: stage) { $0.go(to: .welcome) }
    }

    func testARecordingThatRuns() async throws {
        let recognizer = ReadinessControlledRecognizer()
        let world = try await WindowWorld(.ordinary, recognizer: recognizer)
        worlds.append(world)
        try await world.startRecording(with: recognizer)
        XCTAssertFalse(world.state.liveTranscript.isEmpty, "the words are there while it runs")
        let id = try XCTUnwrap(world.state.liveRecording?.id)
        for look in looks {
            let stage = try await show(world, look)
            // The window opens it by itself.
            try await wait("the page of the recording") { stage.model.page == .said([id]) }
            stage.isSpoken = true
            try await see("live", on: stage)
            stage.isSpoken = false
        }
        world.state.pauseRecording()
        try await wait("a pause") { world.state.meetingState == .paused }
        try await see("live-paused", on: show(world, looks[0]))
        try await world.endRecording()
    }

    /// Long words, another alphabet, and the other direction.
    func testOtherLanguages() async throws {
        let world = try await makeWorld(.ordinary)
        for language in [AppLanguage.german, .russian, .hebrew] {
            L10n.shared.language = language
            for look in looks where !look.isDark || folder == nil {
                let stage = try await show(world, look)
                let mark = "-\(language.rawValue)"
                try await see("home" + mark, on: stage)
                try await see("dictation" + mark, on: stage) { $0.open(WindowWorld.Said.calm.id) }
                try await see("recording" + mark, on: stage) { $0.open(WindowWorld.Said.shop.id) }
                // All of the settings where they have the least room, and the
                // first of them in both windows.
                for (index, group) in SettingsGroup.allCases.enumerated() where index == 0 || look.isNarrow {
                    try await see("settings-\(index + 1)" + mark, on: stage) { $0.openSettings(group) }
                }
            }
        }
    }

    // MARK: - The time

    /// With 5,000 dictations a page comes as it does with five.
    func testAPageComesAtOnceInALargeLibrary() async throws {
        let world = try await makeWorld(.large(5_000))
        XCTAssertEqual(world.state.history.count, 5_000)
        let clock = BusyClock()
        clock.start()
        defer { clock.stop() }

        // The first window of a program also waits for its fonts and for what
        // the system draws with, whatever is in it.
        let look = Look(size: Look.wide, isDark: false)
        _ = try await show(makeWorld(.ordinary), look)
        stage?.close()
        try await time("open the window", limit: Limit.page, clock) { stage = WindowStage(world, look) }
        let shown = try XCTUnwrap(stage)
        try await shown.settle(for: false)
        try check("home of a large library", on: shown)

        let pages: [(String, WindowPage)] = [
            ("a long dictation", .said([WindowWorld.Said.calm.id])),
            ("a meeting", .said([WindowWorld.Said.shop.id])),
            ("three chosen", .said([WindowWorld.Said.calm.id, WindowWorld.Said.dinner.id, WindowWorld.Said.shop.id])),
            ("the dictionary", .dictionary),
            ("the settings", .settings),
            ("the screen", .recordScreen),
            ("the voice", .teachVoice),
            ("home again", .home),
        ]
        for (name, page) in pages {
            try await time(name, limit: Limit.page, clock) { shown.change { $0.go(to: page) } }
            try check(name, on: shown)
        }

        // From one to the next, as the arrow keys do it. The middle one counts:
        // one can always meet something else that the Mac does.
        let ids = Array(world.state.history.prefix(13).map(\.id))
        shown.change { $0.open(ids[0]) }
        try await clock.quiet()
        var spans: [Double] = []
        for id in ids.dropFirst() { spans.append(try await span(clock) { shown.change { $0.open(id) } }) }
        spans.sort()
        let middle = spans[spans.count / 2]
        print(String(format: "WINDOW 5,000 dictations | the next dictation | %.0f ms, worst %.0f ms", middle, spans.last ?? 0))
        XCTAssertLessThan(middle, Limit.nextDictation, "the next dictation")
    }

    /// Main thread, milliseconds, until the app is quiet again.
    private func span(_ clock: BusyClock, _ act: () -> Void) async throws -> Double {
        try await clock.quiet()
        clock.reset()
        let start = CACurrentMediaTime()
        act()
        let own = CACurrentMediaTime() - start
        try await clock.quiet()
        return max(own, clock.total) * 1_000
    }

    private func time(_ name: String, limit: Double, _ clock: BusyClock, _ act: () -> Void) async throws {
        let milliseconds = try await span(clock, act)
        print(String(format: "WINDOW 5,000 dictations | %@ | %.0f ms", name, milliseconds))
        XCTAssertLessThan(milliseconds, limit, name)
    }

    // MARK: - Showing and checking

    /// Both sizes in light and dark for the pictures. A check alone needs each
    /// of them once.
    private var looks: [Look] {
        guard folder != nil else { return [Look(size: Look.wide, isDark: false), Look(size: Look.narrow, isDark: true)] }
        return [Look.wide, Look.narrow].flatMap { [Look(size: $0, isDark: false), Look(size: $0, isDark: true)] }
    }

    private func makeWorld(_ kind: WindowWorld.Kind) async throws -> WindowWorld {
        let world = try await WindowWorld(kind)
        worlds.append(world)
        return world
    }

    private func show(_ world: WindowWorld, _ look: Look) async throws -> WindowStage {
        stage?.close()
        let shown = WindowStage(world, look)
        stage = shown
        try await shown.settle(for: false)
        return shown
    }

    private func wait(
        _ what: String, seconds: Int = 3, file: StaticString = #filePath, line: UInt = #line, until isDone: () -> Bool
    ) async throws {
        for _ in 0..<200 * seconds {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    /// Goes to a page, waits until it stands, checks it and keeps its picture.
    private func see(
        _ page: String, on stage: WindowStage, file: StaticString = #filePath, line: UInt = #line,
        _ act: (WindowModel) -> Void = { _ in }
    ) async throws {
        stage.change(act)
        try await stage.settle(for: folder != nil)
        let picture = try check(page, on: stage, file: file, line: line)
        guard let folder else { return }
        let png = try XCTUnwrap(
            (picture.retagging(with: .sRGB) ?? picture).representation(using: .png, properties: [:]), file: file, line: line
        )
        try png.write(to: folder.appending(path: "\(page)-\(stage.name).png"))
    }

    @discardableResult
    private func check(
        _ page: String, on stage: WindowStage, file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSBitmapImageRep {
        let picture = try stage.picture()
        let name = "\(page), \(stage.name)"
        let all = CGRect(origin: .zero, size: stage.size)
        XCTAssertGreaterThan(picture.ink(in: all), 0.002, "\(name): the window is one flat colour", file: file, line: line)
        XCTAssertGreaterThan(picture.ink(in: stage.page), NSBitmapImageRep.emptyInk, "\(name): the page is empty", file: file, line: line)
        if let list = stage.list {
            XCTAssertGreaterThan(picture.ink(in: list), NSBitmapImageRep.emptyInk, "\(name): the list is empty", file: file, line: line)
        }
        XCTAssertEqual(stage.outside, [], "\(name): something is outside of the window", file: file, line: line)
        return picture
    }
}

// MARK: - The window

private struct Look {
    static let wide = NSSize(width: 1_280, height: 800)
    static let narrow = NSSize(width: 760, height: 640)

    let size: NSSize
    let isDark: Bool

    var isNarrow: Bool { size.width < WindowShape.narrow }
    var name: String { "\(Int(size.width))-\(isDark ? "dark" : "light")" }
}

/// One window far outside the screen, and what is seen in it.
@MainActor
private final class WindowStage {
    let model = WindowModel()
    let size: NSSize
    let name: String
    /// Somebody speaks while it is looked at.
    var isSpoken = false
    private let world: WindowWorld
    private let window: NSWindow
    private var isOpen = true
    private var isPlaced = false

    init(_ world: WindowWorld, _ look: Look) {
        self.world = world
        size = look.size
        name = look.name
        window = OffstageWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        // As the scene in `OpenRambleApp` asks for it.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        let page = RambleWindow(state: world.state, window: model)
            .environment(\.colorScheme, look.isDark ? .dark : .light)
            // Not the AI apps and the tools of whoever runs this.
            .environment(\.homeFolder, world.harness.root)
            // Nothing is caught halfway to its place.
            .transaction { change in
                change.animation = nil
                change.disablesAnimations = true
            }
        window.contentViewController = NSHostingController(rootView: page)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        window.layoutIfNeeded()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        window.close()
        window.contentViewController = nil
    }

    func change(_ act: (WindowModel) -> Void) {
        var atOnce = Transaction(animation: nil)
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { act(model) }
    }

    /// Until the page stands: what it reads from the disk has come, and for a
    /// picture its reeds have grown. A field paints its next picture when the
    /// clock of its screen asks for one. This window is on no screen, so its
    /// clock never does, and the fields are asked here.
    func settle(for picture: Bool) async throws {
        var turn = 0
        while turn < (!picture ? 6 : !growing.isEmpty ? 40 : hasVoice ? 30 : 10) {
            if isSpoken { world.hearBothSides(loud: turn % 5 == 4 ? 0.02 : 0.32) }
            if picture { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window) }
            try await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
            // SwiftUI brings the strip with the button of the list by itself,
            // and a window may grow by it. Once: a page that asks for more than
            // there is has to be seen.
            if !isPlaced, turn == 3 {
                isPlaced = true
                window.setContentSize(size)
            }
            turn += 1
        }
    }

    // MARK: What is seen

    /// Where the page is, in points from the top left corner of the window. The
    /// Record button does not count: it is there on an empty page too.
    var page: CGRect {
        let list = list?.width ?? 0
        let foot: CGFloat = shape.showsList ? 12 : 90
        let start = L10n.shared.language.isRightToLeft ? 12 : max(12, list)
        return CGRect(x: start, y: 56, width: size.width - max(12, list) - 12, height: size.height - 56 - foot)
    }

    /// Where the list is, under the window's own buttons.
    var list: CGRect? {
        guard shape.showsList else { return nil }
        let start = L10n.shared.language.isRightToLeft ? size.width - WindowShape.listWidth : 0
        return CGRect(x: start, y: 56, width: WindowShape.listWidth, height: size.height - 56 - 90)
    }

    private var shape: WindowShape {
        WindowShape(width: size.width, isListHidden: model.isListHidden, page: model.page)
    }

    /// The window's content and its buttons, two pixels to a point.
    func picture() throws -> NSBitmapImageRep {
        let content = try XCTUnwrap(window.contentView)
        let frame = content.superview ?? content
        frame.layoutSubtreeIfNeeded()
        let picture = try drawing(ofWindow: frame)

        // A field of reeds draws itself on a layer of its own, and such a layer
        // may be left out of a picture of the views around it. Then the picture
        // is the same without the field, and the field is drawn on top.
        let fields = fields
        guard !fields.isEmpty else { return picture }
        // The rows of a list go on under its edge. Asked now: nothing of a view
        // that is hidden can be seen.
        let parts = fields.map { Self.place(of: $0.visibleRect, of: $0, in: frame) }
        fields.forEach { $0.isHidden = true }
        defer { fields.forEach { $0.isHidden = false } }
        let bare = try drawing(ofWindow: frame)
        let missing = zip(fields, parts).filter { !$1.isEmpty && picture.isSame(as: bare, in: $1) }
        // Where a list shows one of its lines, one that is not there is covered.
        let shown = Set(fields.map(ObjectIdentifier.init)).subtracting(missing.map { ObjectIdentifier($0.0) })
        let drawn = zip(fields, parts).filter { shown.contains(ObjectIdentifier($0)) && !$1.isEmpty }.compactMap(\.0.enclosingScrollView)
        for (field, seen) in missing where !drawn.contains(where: { $0 === field.enclosingScrollView }) {
            let place = Self.place(of: field.bounds, of: field, in: frame)
            field.isHidden = false
            let reeds = try drawing(of: field, scale: 2)
            field.isHidden = true
            picture.lay(reeds, at: place, within: seen)
        }
        return picture
    }

    /// All views of the window. Before macOS 27 such a picture has a hole for
    /// each `ScrollView`: what softens the edge of its content, which the screen
    /// draws right, wipes the whole of it out. There the edge is left away.
    private func drawing(ofWindow frame: NSView) throws -> NSBitmapImageRep {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 else { return try drawing(of: frame, scale: 2) }
        let edges = Self.views(in: frame).filter { String(describing: type(of: $0)) == "NSScrollPocket" }
        edges.forEach { $0.isHidden = true }
        defer { edges.forEach { $0.isHidden = false } }
        return try drawing(of: frame, scale: 2)
    }

    private func drawing(of view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        let picture = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((size.width * scale).rounded())),
            pixelsHigh: max(1, Int((size.height * scale).rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The fields that grow when their page comes. The line of a row stands.
    private var growing: [FieldLayer] { fields.filter { $0.bounds.height > RowLine.height } }

    /// The line of the player grows too, for a second once its sound is read.
    private var hasVoice: Bool {
        guard let content = window.contentView else { return false }
        return Self.views(in: content).contains { $0 is VoiceReedsView && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
    }

    /// The fields of reeds that can be seen.
    private var fields: [FieldLayer] {
        guard let content = window.contentView else { return [] }
        return Self.views(in: content).compactMap { $0 as? FieldLayer }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
        }
    }

    // MARK: What is outside

    /// The parts that reach over the top or the bottom of the window, and the
    /// window itself when it grew. A page that asks for more height than there
    /// is pushes them there: once it left a window with nothing in it.
    var outside: [String] {
        guard let content = window.contentView else { return ["there is no window"] }
        let bounds = content.bounds
        var found: [String] = []
        if abs(bounds.width - size.width) > 1 || abs(bounds.height - size.height) > 1 {
            found.append("the window is \(Int(bounds.width)) by \(Int(bounds.height))")
        }
        // What scrolls may be as long as it likes, so nobody looks into it.
        for view in Self.views(in: content, intoScrolling: false) {
            let isScroll = view is NSScrollView
            guard isScroll || view is FieldLayer, view.bounds.height > 0 else { continue }
            let place = Self.place(of: view.bounds, of: view, in: content)
            // The glow of a sun reaches over its field, never under it.
            if place.maxY > bounds.height + 1 || (isScroll && place.minY < -1) {
                found.append("\(isScroll ? "a scroll view" : "a field") from \(Int(place.minY)) to \(Int(place.maxY))")
            }
        }
        return found
    }

    /// In points from the top left corner of `root`.
    private static func place(of part: NSRect, of view: NSView, in root: NSView) -> CGRect {
        let place = root.convert(part, from: view)
        guard !root.isFlipped else { return place }
        return CGRect(x: place.minX, y: root.bounds.height - place.maxY, width: place.width, height: place.height)
    }

    private static func views(in root: NSView, intoScrolling: Bool = true) -> [NSView] {
        root.subviews.filter { !$0.isHidden }.flatMap { view -> [NSView] in
            if !intoScrolling, view is NSScrollView { return [view] }
            return [view] + views(in: view, intoScrolling: intoScrolling)
        }
    }
}

/// A window that never takes the keyboard, and that stays where it was put, on a
/// small screen too. It says that it can be seen, because a field of reeds rests
/// while its window cannot.
private final class OffstageWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private extension NSBitmapImageRep {
    /// A part with less ink than this has nothing on it.
    static let emptyInk = 0.001

    /// Lays another picture on this one, as far as `seen` goes. Both places are
    /// in points from the top left corner.
    func lay(_ other: NSBitmapImageRep, at place: CGRect, within seen: CGRect) {
        func fromTheFoot(_ part: CGRect) -> NSRect {
            NSRect(x: part.minX, y: size.height - part.maxY, width: part.width, height: part.height)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: self)
        fromTheFoot(seen).clip()
        other.draw(
            in: fromTheFoot(place), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
        )
    }

    /// The share of a part of the picture that is not in the colour most of it
    /// has. The part is in points from the top left corner.
    func ink(in part: CGRect) -> Double {
        guard let bitmapData, samplesPerPixel == 4, bitsPerSample == 8 else { return 0 }
        let pixels = pixels(of: part)
        var counts = [Int](repeating: 0, count: 1 << 15)
        var total = 0
        for y in stride(from: pixels.top, to: pixels.bottom, by: 2) {
            var pixel = bitmapData + y * bytesPerRow + pixels.left * 4
            for _ in stride(from: pixels.left, to: pixels.right, by: 2) {
                let red = Int(pixel[0] >> 3), green = Int(pixel[1] >> 3), blue = Int(pixel[2] >> 3)
                counts[red << 10 | green << 5 | blue] += 1
                total += 1
                pixel += 8
            }
        }
        return total == 0 ? 0 : 1 - Double(counts.max() ?? 0) / Double(total)
    }

    /// Whether a part is the same in another picture of the same size.
    func isSame(as other: NSBitmapImageRep, in part: CGRect) -> Bool {
        guard let mine = bitmapData, let theirs = other.bitmapData, bytesPerRow == other.bytesPerRow,
              pixelsHigh == other.pixelsHigh, samplesPerPixel == 4, bitsPerSample == 8 else { return false }
        let pixels = pixels(of: part)
        guard pixels.right > pixels.left else { return true }
        for y in pixels.top..<max(pixels.top, pixels.bottom) {
            let start = y * bytesPerRow + pixels.left * 4
            if memcmp(mine + start, theirs + start, (pixels.right - pixels.left) * 4) != 0 { return false }
        }
        return true
    }

    private func pixels(of part: CGRect) -> (left: Int, right: Int, top: Int, bottom: Int) {
        let scale = size.width > 0 ? CGFloat(pixelsWide) / size.width : 1
        func inside(_ value: CGFloat, _ end: Int) -> Int { min(end, max(0, Int((value * scale).rounded()))) }
        return (
            inside(part.minX, pixelsWide), inside(part.maxX, pixelsWide),
            inside(part.minY, pixelsHigh), inside(part.maxY, pixelsHigh)
        )
    }
}

// MARK: - The clock

/// How long the main thread works, from every waking of its run loop to its
/// next sleep: the rule of `SpeedLab`.
@MainActor
private final class BusyClock {
    private(set) var total = 0.0
    private var woke: CFTimeInterval?
    private var observers: [CFRunLoopObserver] = []

    func reset() {
        total = 0
        // The turn that runs now counts from here.
        if woke != nil { woke = CACurrentMediaTime() }
    }

    /// Waits until the main thread has had nothing to do for a while.
    func quiet() async throws {
        var calm = 0
        for _ in 0..<80 {
            let before = total
            try await Task.sleep(for: .milliseconds(50))
            calm = total - before < 0.004 ? calm + 1 : 0
            if calm == 3 { return }
        }
    }

    func start() {
        observe(.afterWaiting, order: .min) { $0.woke = CACurrentMediaTime() }
        observe([.beforeWaiting, .exit], order: .max) { clock in
            guard let woke = clock.woke else { return }
            clock.woke = nil
            clock.total += CACurrentMediaTime() - woke
        }
    }

    func stop() {
        observers.forEach { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observers = []
    }

    private func observe(_ moment: CFRunLoopActivity, order: CFIndex, _ note: @escaping @MainActor (BusyClock) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self { note(self) } }
        }
        guard let observer else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }
}
