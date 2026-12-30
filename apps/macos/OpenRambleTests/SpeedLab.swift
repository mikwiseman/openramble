import AppKit
import DictationAudio
import DictationCore
import QuartzCore
import SwiftUI
import XCTest

/// How long the screens keep the main thread, measured on a real window.
///
/// Opt-in, because it needs a few minutes and a screen: `scripts/speed-lab.sh`
/// runs it, in the optimized build, and every other run skips it. The window is
/// really on the screen, or macOS would not draw it, but nearly transparent and
/// deaf to the mouse, so whoever sits at the Mac can go on working. The library
/// in it is made up: random words, silent sound.
///
/// What counts is the time the main thread is busy. While it is, the app cannot
/// answer a click, and a stretch longer than a picture of the display (8.3 ms at
/// 120 Hz, 16.7 at 60) is a movement that stutters.
@MainActor
final class SpeedLab: XCTestCase {
    private struct Line: Encodable {
        var label: String
        var scenario: String
        var takes: Int
        var recordings: Int
        /// Main thread, milliseconds: for each action, or for each second of
        /// something that goes on.
        var busyMedian: Double
        var busyWorst: Double
        /// The longest single stretch in which nothing could be answered.
        var longestStretch: Double
        /// All threads of this process, milliseconds of processor time.
        var processor: Double
        /// Pictures the main thread could have shown in a second, for something
        /// that goes on, and how many a second came late.
        var pictures: Double?
        var late: Double?
        /// Pictures of the large field of reeds that were drawn in a second.
        var reeds: Double?
    }

    private var harness: AppHarness!
    private var windows: [NSWindow] = []
    private let meter = MainThreadMeter()
    private var lines: [Line] = []
    private var label = ""
    private var takes = 0
    private var recordings = 0

    func testEveryScreen() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["SPEED_LAB_OUT"] else { throw XCTSkip("Run scripts/speed-lab.sh.") }
        label = environment["SPEED_LAB_LABEL"] ?? "unlabelled"
        NSApplication.shared.setActivationPolicy(.accessory)
        LargeReeds.count()
        meter.start()
        defer { meter.stop() }

        let sizes = (environment["SPEED_LAB_TAKES"] ?? "300,3000").split(separator: ",").compactMap { Int($0) }
        for size in sizes {
            takes = size
            recordings = max(12, size / 25)
            try await library()
        }
        try await store()

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = try lines.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: folder.appending(path: "\(label).jsonl"))
        for line in lines {
            print(String(
                format: "SPEED %@ | %d takes | %@ | busy %.1f ms (worst %.1f) | longest %.1f ms | cpu %.1f ms | %@",
                line.label, line.takes, line.scenario, line.busyMedian, line.busyWorst, line.longestStretch, line.processor,
                line.pictures.map {
                    String(format: "%.0f pictures/s, %.1f late/s, %.0f of the reeds", $0, line.late ?? 0, line.reeds ?? 0)
                } ?? ""
            ))
        }
    }

    // MARK: - The scenarios

    private func library() async throws {
        let harness = try AppHarness()
        self.harness = harness
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set(false, forKey: "coverHistoryText")
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("And then we looked at the numbers once more, because nobody was quite sure.")
        harness.recognizer = recognizer
        let made = try fill(harness)
        let state = harness.makeState()
        state.coverHistoryText = false
        for _ in 0..<6_000 where !state.isEngineReady { try await Task.sleep(for: .milliseconds(10)) }

        // Opening the window.
        let place = WindowModel()
        var window: NSWindow!
        try await each("Open the window", times: 3) {
            self.close(window)
            window = self.show(state, at: place)
        }
        defer { for window in windows { close(window) } }
        // Home with its reeds, and nobody touches anything.
        try await going("At rest", seconds: 5, countingPictures: false)

        guard let table = descendant(NSTableView.self, of: window.contentView) else {
            return XCTFail("the list has no table")
        }
        // A heading for each day stands between the rows.
        let rows = (0..<table.numberOfRows).filter { table.delegate?.tableView?(table, isGroupRow: $0) != true }

        var next = 1
        try await each("Choose another dictation", times: 12) {
            table.selectRowIndexes([rows[min(next, rows.count - 1)]], byExtendingSelection: false)
            next += 1
        }
        if let scroll = table.enclosingScrollView {
            let page = scroll.contentView.bounds.height
            try await going("Scroll the list", seconds: 3) { time in
                let place = CGFloat(time) * page * 2
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(place, max(0, table.bounds.height - page))))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            scroll.contentView.scroll(to: .zero)
        }
        try await each("A new dictation arrives", times: 8) {
            state.history.insert(
                HistoryEntry(date: .now, text: Words.some(24, seed: UInt64(next)), audioFileName: nil, durationSeconds: 9, appName: "Notes"),
                at: 0
            )
            next += 1
        }
        try await each("Something else in the app changes", times: 12) { state.isRamblePaused.toggle() }
        for (name, page) in [("Settings", WindowPage.settings), ("the dictionary", .dictionary), ("Home", .home)] {
            try await each("Turn to \(name)", times: 1) { place.go(to: page) }
        }
        try await each("Search for a word", times: 3, answersWithin: .milliseconds(500)) {
            place.search.query = place.search.query.isEmpty ? "bridge" : place.search.query + "s"
        }
        place.search.query = ""

        // Ten minutes of talk without a new line.
        let player = RecordingPlayer()
        var page: NSWindow!
        let ramble = HistoryEntry(
            date: .now, text: Words.some(1_500, seed: 1), audioFileName: nil, durationSeconds: 600, appName: "Notes"
        )
        try await each("Open a dictation of 1,500 words", times: 3, answersWithin: .milliseconds(200)) {
            self.close(page)
            page = self.show(
                DictationPage(state: state, window: WindowModel(), entry: ramble, player: player),
                size: NSSize(width: 1000, height: 800)
            )
        }
        close(page)

        // One recording page, and the same while it plays.
        let recording = try XCTUnwrap(state.recordings.first { $0.id == made })
        try await each("Open an hour's transcript", times: 3) {
            self.close(page)
            page = self.show(
                RecordedPage(state: state, window: WindowModel(), recording: recording, player: player),
                size: NSSize(width: 1000, height: 800)
            )
        }
        player.toggle()
        try await going("Play an hour's recording", seconds: 4)
        player.pause()
        close(page)

        // Recording: ten loudnesses a second, a clock, the field of reeds.
        state.startRecording()
        for _ in 0..<6_000 where state.meetingState != .recording { try await Task.sleep(for: .milliseconds(10)) }
        if let live = state.liveRecording { place.open(live.id) }
        try await Task.sleep(for: .seconds(1))
        let voice = Task.detached { [capture = harness.meetingCapture] in
            var count = 0.0
            while !Task.isCancelled {
                let loud = Float(0.02 + 0.3 * abs(sin(count * 0.7)))
                capture.onLevels?(MeetingCapture.Levels(microphone: loud, system: 0))
                count += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        try await going("Record, nothing said yet", seconds: 5)

        // Fifty minutes of words, and one more sentence every half second.
        let frames = 32_000
        let writer = MeetingWriter(directory: try XCTUnwrap(harness.meetingCapture.directory))
        try writer.open()
        func say(_ index: Int) throws {
            try writer.append(
                microphone: [Float](repeating: 0.5, count: frames), system: [Float](repeating: 0, count: frames)
            )
            harness.meetingCapture.emitSegment(
                MeetingSegmentRef(channel: .microphone, startFrame: index * frames, frameCount: frames)
            )
        }
        for index in 0..<400 { try say(index) }
        for _ in 0..<6_000 where state.transcriptBacklogSeconds > 0 { try await Task.sleep(for: .milliseconds(10)) }
        var said = 400
        var sinceWords = 0.0
        try await going("Record, words arriving", seconds: 5) { time in
            guard time - sinceWords > 0.5 else { return }
            sinceWords = time
            try? say(said)
            said += 1
        }
        try await each("Choose a dictation while recording", times: 8) {
            table.selectRowIndexes([rows[min(next, rows.count - 1)]], byExtendingSelection: false)
            next += 1
        }
        voice.cancel()
        try writer.finish()
        state.stopRecording()
        for _ in 0..<6_000 where state.meetingState != .idle { try await Task.sleep(for: .milliseconds(10)) }
        close(window)

        // The other pages, each in a window that opens on it.
        for group in SettingsGroup.allCases {
            try await open("Open Settings, \(group.rawValue)", state) { $0.openSettings(group) }
        }
        try await open("Open the dictionary", state) { $0.go(to: .dictionary) }
        try await open("Open Welcome", state, thenLook: "Look at Welcome") { $0.go(to: .welcome) }
    }

    private func open(
        _ scenario: String, _ state: AppState, thenLook look: String? = nil, _ turn: (WindowModel) -> Void
    ) async throws {
        var window: NSWindow?
        try await each(scenario, times: 3) {
            self.close(window)
            let place = WindowModel()
            turn(place)
            window = self.show(state, at: place)
        }
        if let look { try await going(look, seconds: 3) }
        close(window)
    }

    /// What each finished dictation costs before its words can appear.
    private func store() async throws {
        for count in [300, 3_000, 20_000] {
            takes = count
            recordings = 0
            let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "speed-lab-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(Self.dictations(count, sound: nil)).write(to: folder.appending(path: "history.json"))
            let store = DictationHistoryStore(directory: folder)
            let sound = folder.appending(path: "take.wav")
            try Self.silence(seconds: 2).write(to: sound)
            try await each("Keep one dictation on disk", times: 5) {
                _ = try? store.record(text: "A few more words.", audio: sound, limit: DictationHistoryStore.keepAll)
            }
        }
    }

    // MARK: - Measuring

    /// Something the person does once: the time until the app is quiet again.
    /// What answers a little later, like a search, says how long to wait for it.
    private func each(
        _ scenario: String, times: Int, answersWithin wait: Duration = .zero, _ act: () throws -> Void
    ) async throws {
        var busy: [Double] = [], longest = 0.0, processor: [Double] = []
        for _ in 0..<times {
            try await quiet()
            let before = Self.processorTime()
            meter.reset()
            let start = CACurrentMediaTime()
            try act()
            // The rest of this turn belongs to the action too.
            let own = CACurrentMediaTime() - start
            try await Task.sleep(for: wait)
            try await quiet()
            busy.append(max(own, meter.busy) * 1_000)
            longest = max(longest, max(own, meter.longest) * 1_000)
            processor.append((Self.processorTime() - before) * 1_000)
        }
        add(scenario, busy: busy, longest: longest, processor: processor.sorted()[times / 2])
    }

    /// Something that goes on: the time taken from each second. Counting the
    /// pictures wakes the main thread for each of them, so at rest nobody does.
    private func going(
        _ scenario: String, seconds: Int, countingPictures: Bool = true, _ act: ((TimeInterval) -> Void)? = nil
    ) async throws {
        guard let view = windows.last?.contentView else { return }
        let screen = ScreenClock(view: view, act: act)
        try await Task.sleep(for: .milliseconds(300))
        var busy: [Double] = [], longest = 0.0
        if countingPictures { screen.start() }
        let reeds = LargeReeds.pictures
        let before = Self.processorTime()
        for _ in 0..<seconds {
            meter.reset()
            try await Task.sleep(for: .seconds(1))
            busy.append(meter.busy * 1_000)
            longest = max(longest, meter.longest * 1_000)
        }
        let processor = (Self.processorTime() - before) * 1_000 / Double(seconds)
        screen.stop()
        let drawn = Double(LargeReeds.pictures - reeds) / Double(seconds)
        add(
            scenario, busy: busy, longest: longest, processor: processor,
            pictures: countingPictures ? Double(screen.pictures) / Double(seconds) : nil,
            late: countingPictures ? Double(screen.late) / Double(seconds) : nil,
            reeds: drawn
        )
    }

    private func add(
        _ scenario: String, busy: [Double], longest: Double, processor: Double,
        pictures: Double? = nil, late: Double? = nil, reeds: Double? = nil
    ) {
        lines.append(Line(
            label: label, scenario: scenario, takes: takes, recordings: recordings,
            busyMedian: busy.sorted()[busy.count / 2], busyWorst: busy.max() ?? 0, longestStretch: longest,
            processor: processor, pictures: pictures, late: late, reeds: reeds
        ))
    }

    /// Waits until the main thread has had nothing to do for a while.
    private func quiet() async throws {
        for _ in 0..<60 {
            let before = meter.total
            try await Task.sleep(for: .milliseconds(120))
            if meter.total - before < 0.006 { return }
        }
    }

    private static func processorTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    // MARK: - The window

    /// A test program reads no events, so the system never tells it that its
    /// window is seen, and nothing moves in a window that nobody sees.
    private final class Seen: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    private func show(_ state: AppState, at place: WindowModel) -> NSWindow {
        show(RambleWindow(state: state, window: place), size: NSSize(width: 1370, height: 900))
    }

    /// Closed and gone. A closed window that keeps its views goes on following
    /// the app, and its work would be counted with that of the next one.
    private func close(_ window: NSWindow?) {
        guard let window else { return }
        window.close()
        window.contentViewController = nil
        windows.removeAll { $0 === window }
    }

    private func show(_ view: some View, size: NSSize) -> NSWindow {
        let window = Seen(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(size)
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.level = .floating
        if let screen = NSScreen.main { window.setFrameOrigin(screen.visibleFrame.origin) }
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    private func descendant<T: NSView>(_ type: T.Type, of view: NSView?) -> T? {
        guard let view else { return nil }
        if let found = view as? T { return found }
        for child in view.subviews { if let found = descendant(type, of: child) { return found } }
        return nil
    }

    // MARK: - The library

    /// Puts a made-up library on disk and returns its longest recording.
    private func fill(_ harness: AppHarness) throws -> UUID {
        let folder = try AppPaths(root: harness.root).support().appending(path: "History")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.silence(seconds: 1).write(to: folder.appending(path: "take.wav"))
        try JSONEncoder().encode(Self.dictations(takes, sound: "take.wav")).write(to: folder.appending(path: "history.json"))

        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        var longest: UUID?
        for index in 0..<recordings {
            let isLong = index == 0
            let recording = MeetingRecordingMetadata(
                startedAt: Date(timeIntervalSinceNow: -Double(index) * 40_000 - 100),
                duration: isLong ? 3_600 : 90,
                title: index.isMultiple(of: 3) ? Words.some(3, seed: UInt64(index)) : nil,
                systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true),
                endReason: .stoppedByUser,
                transcriptionState: .complete
            )
            try store.write(recording)
            let turns = isLong ? 500 : 12
            try store.write(MeetingTranscript(
                utterances: (0..<turns).map { turn in
                    MeetingUtterance(
                        channel: turn.isMultiple(of: 2) ? .microphone : .system,
                        start: Double(turn) * 7.2, end: Double(turn) * 7.2 + 7,
                        text: Words.some(18 + turn % 30, seed: UInt64(index * 1_000 + turn))
                    )
                },
                decodedFrames: [.microphone: 16_000, .system: 16_000]
            ), for: recording.id)
            if isLong {
                longest = recording.id
                try Self.silence(seconds: 60).write(
                    to: store.directory(for: recording.id).appending(path: MeetingWriter.audioFileName)
                )
            }
        }
        return try XCTUnwrap(longest)
    }

    private static func dictations(_ count: Int, sound: String?) -> [HistoryEntry] {
        (0..<count).map { index in
            // Most are a sentence or two; every twelfth is a long ramble.
            let words = index % 12 == 5 ? 320 : 6 + (index * 7) % 40
            return HistoryEntry(
                date: Date(timeIntervalSinceNow: -Double(index) * 1_700),
                text: Words.some(words, seed: UInt64(index)),
                audioFileName: sound, durationSeconds: Double(words) * 0.4,
                language: "en", appName: ["Notes", "Mail", "Cursor", "Claude"][index % 4]
            )
        }
    }

    /// Sound with nothing in it, as a WAV of 16 kHz.
    private static func silence(seconds: Int) -> Data {
        let bytes = UInt32(seconds * 32_000)
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + bytes); put("WAVEfmt "); put32(16); put16(1); put16(1)
        put32(16_000); put32(32_000); put16(2); put16(16); put("data"); put32(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }
}

/// Repeatable made-up sentences.
private enum Words {
    private static let list = """
    the and then we looked at numbers once more because nobody was quite sure about plan for spring garden \
    window letter morning coffee bridge river quiet market train ticket answer question simple better slowly \
    perhaps tomorrow evening people voice paper kitchen blue green small large open close write read listen
    """.split(separator: " ").map(String.init)

    static func some(_ count: Int, seed: UInt64) -> String {
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let words = (0..<max(1, count)).map { index -> String in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let word = list[Int((state >> 33) % UInt64(list.count))]
            return index % 11 == 10 ? word + "." : word
        }
        return words.joined(separator: " ").capitalizedFirst + "."
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// How long the main thread works between two rests of its run loop.
@MainActor
private final class MainThreadMeter {
    private(set) var busy = 0.0
    private(set) var longest = 0.0
    private(set) var total = 0.0
    private var woke: CFTimeInterval?
    private var observers: [CFRunLoopObserver] = []

    func reset() {
        busy = 0
        longest = 0
        // The turn that is running now counts from here.
        if woke != nil { woke = CACurrentMediaTime() }
    }

    func start() {
        // Woken before anything else runs, asleep after everything has.
        observe(.afterWaiting, order: .min) { $0.woke = CACurrentMediaTime() }
        observe([.beforeWaiting, .exit], order: .max) { meter in
            guard let woke = meter.woke else { return }
            let span = CACurrentMediaTime() - woke
            meter.woke = nil
            meter.busy += span
            meter.total += span
            meter.longest = max(meter.longest, span)
        }
    }

    func stop() {
        observers.forEach { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observers = []
    }

    private func observe(_ moment: CFRunLoopActivity, order: CFIndex, _ note: @escaping @MainActor (MainThreadMeter) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self { note(self) } }
        }
        guard let observer else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }
}

/// The display's own clock on the main thread: a picture it could not start in
/// time is one a person sees as a stutter.
@MainActor
private final class ScreenClock: NSObject {
    private(set) var pictures = 0
    private(set) var late = 0
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var begun = 0.0
    private weak var view: NSView?
    private let act: ((TimeInterval) -> Void)?

    init(view: NSView, act: ((TimeInterval) -> Void)?) {
        self.view = view
        self.act = act
    }

    func start() {
        begun = CACurrentMediaTime()
        link = view?.displayLink(target: self, selector: #selector(turn))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func turn(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let last, now - last > link.duration * 1.6 { late += 1 }
        last = now
        pictures += 1
        act?(now - begun)
    }
}

/// Counts how often the large field of reeds puts a picture on the screen.
@MainActor
private enum LargeReeds {
    static var pictures = 0
    private static var isCounting = false

    static func count() {
        guard !isCounting,
              let method = class_getInstanceMethod(FieldLayer.self, #selector(NSView.updateLayer)) else { return }
        isCounting = true
        typealias Old = @convention(c) (NSView, Selector) -> Void
        let old = unsafeBitCast(method_getImplementation(method), to: Old.self)
        let new: @convention(block) (NSView) -> Void = { view in
            MainActor.assumeIsolated { if view.bounds.width > 300, view.bounds.height > 100 { pictures += 1 } }
            old(view, #selector(NSView.updateLayer))
        }
        method_setImplementation(method, imp_implementationWithBlock(new))
    }
}
