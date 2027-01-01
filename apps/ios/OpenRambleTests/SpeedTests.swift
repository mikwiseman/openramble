import AVFoundation
import DictationCore
import LocalASR
@testable import OpenRamble
import RambleDevices
import SwiftUI
import UIKit
import XCTest

/// How long the app holds the main thread, on a made-up library in a temporary
/// folder: 300 and 3,000 dictations, and one that is an hour long.
///
/// Numbers, not judgements: `scripts/speed-ios.sh` builds this optimized, runs
/// it and prints the table. In an ordinary test run it is skipped. What must
/// never become slow again has a test of its own in `StaysFastTests`.
@MainActor
final class SpeedTests: XCTestCase {
    private func onlyWhenAsked() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RAMBLE_SPEED"] != nil, "Run scripts/speed-ios.sh")
    }

    func testWith300() throws { try walkThrough(count: 300) }
    func testWith3000() throws { try walkThrough(count: 3_000) }

    private func walkThrough(count: Int) throws {
        try onlyWhenAsked()
        let library = try Library(count: count)
        defer { library.clean() }

        var rig: SpeedRig!
        Stage.report("Read the list from the disk", count) { _ = TakeStore(root: library.root) }
        Stage.report("The rest of the app's start", count) {
            rig = SpeedRig(store: TakeStore(root: library.root))
        }
        rig.openModel()

        let home = Stage()
        Stage.report("History, first picture", count) { home.show(rig.dress(HomeView())) }
        Stage.report("History, the second after", count, settling: 1) {}

        if let list = home.find(UICollectionView.self) {
            Stage.frames("Scroll History, one picture", count, frames: 240) { _ in
                list.contentOffset.y = min(list.contentOffset.y + 160, max(0, list.contentSize.height - list.bounds.height))
                home.draw()
            }
            list.setContentOffset(.zero, animated: false)
            home.draw(); Stage.run(0.3)
        } else { XCTFail("no list on the page") }

        // What every step of a dictation does to the list on the screen.
        var last = try XCTUnwrap(rig.store.takes.last)
        last.duration += 1
        Stage.report("One dictation changes, saved and drawn", count, settling: 0.2) {
            rig.store.update(last)
            home.draw()
        }

        let id = rig.store.takes[count / 2].id
        Stage.report("Open a dictation from History", count, settling: 0.8) {
            rig.dictation.pendingSpotlightTakeID = id
            home.draw()
        }
        home.close()

        // Three seconds of recording, with the words arriving, over the list.
        let recording = Stage()
        recording.show(rig.dress(HomeView()))
        Stage.run(0.5)
        Stage.report("Start recording", count) {
            Stage.wait { await rig.dictation.start() }
            recording.draw()
        }
        Stage.report("Recording, a second of it", count, settling: 3, per: 3) {}
        Stage.report("Stop, to the words on the page", count) {
            Stage.wait { await rig.dictation.finish() }
            Stage.run(until: { rig.dictation.phase == .idle && rig.store.takes.last?.state == .written })
            recording.draw()
        }
        Stage.report("The two seconds after", count, settling: 2) {}
        recording.close()

        let searching = Stage()
        searching.show(rig.dress(HomeView(searching: true)))
        Stage.run(0.6)
        if let field = searching.find(UITextField.self) {
            for (index, letter) in "forest".enumerated() {
                Stage.report("Search, letter \(index + 1)", count, settling: 0.6) {
                    field.insertText(String(letter))
                    searching.draw()
                }
            }
        } else { XCTFail("no search field on the page") }
        searching.close()

        for (name, page) in [
            ("Settings, first picture", AnyView(SettingsView())),
            ("Your numbers, first picture", AnyView(NumbersView(stats: rig.numbers))),
        ] {
            let sheet = Stage()
            Stage.report(name, count, settling: 0.5) { sheet.show(rig.dress(page)) }
            sheet.close()
        }
    }

    func testTheHour() throws {
        try onlyWhenAsked()
        let library = try Library(count: 20, withTheHour: true)
        defer { library.clean() }
        let rig = SpeedRig(store: TakeStore(root: library.root))
        rig.openModel()

        for (name, id) in [("one paragraph", library.hour), ("in paragraphs", library.hourInParagraphs)] {
            let page = Stage()
            let player = AudioPlayer()
            Stage.report("An hour \(name): open", 9_000, settling: 1) {
                page.show(rig.dress(NavigationStack { TakeView(id: id, player: player) }))
            }
            if let scroll = page.find(UIScrollView.self) {
                Stage.frames("An hour \(name): scroll, one picture", 9_000, frames: 60) { _ in
                    scroll.contentOffset.y = min(scroll.contentOffset.y + 160, max(0, scroll.contentSize.height - scroll.bounds.height))
                    page.draw()
                }
            }
            let sound = try XCTUnwrap(rig.store.take(id).flatMap(rig.store.audioURL))
            Stage.report("An hour \(name): play, first second", 9_000, settling: 1) { player.play(sound, from: 600) }
            Stage.report("An hour \(name): play, a second of it", 9_000, settling: 5, per: 5) {}
            player.stop()
            page.close()
        }

        let history = Stage()
        Stage.report("History with two hours on it, first picture", 22, settling: 0.5) {
            history.show(rig.dress(HomeView()))
        }
        history.close()
    }
}

// MARK: - The made-up library

struct Library {
    let root: URL
    let hour = UUID()
    let hourInParagraphs = UUID()

    /// `count` dictations of 4 to 160 words, about eight a day, each with a sound.
    init(count: Int, withTheHour: Bool = false) throws {
        root = URL.temporaryDirectory.appending(path: "speed-\(UUID().uuidString)", directoryHint: .isDirectory)
        let audio = root.appending(path: "audio", directoryHint: .isDirectory)
        let times = root.appending(path: "times", directoryHint: .isDirectory)
        for folder in [audio, times] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var luck = Luck(seed: 7)
        // One sound under every name: it takes the room of one.
        let voice = root.appending(path: "voice.wav")
        try Self.sound(seconds: 30, to: voice, samples: (0..<480_000).map { at in
            let time = Double(at) / 16_000
            return Int16(9_000 * abs(sin(time * 1.7) * sin(time * 0.31)) * sin(time * 1_382))
        })
        let now = Date.now.addingTimeInterval(-3_600)
        var takes: [Take] = []
        for index in 0..<count {
            let words = 4 + Int(luck.next() % 157)
            var take = Take(
                recordedAt: now.addingTimeInterval(-Double(count - index) * 10_800), duration: Double(words) * 0.4,
                text: Self.words(words, &luck), state: .written
            )
            let name = "\(take.id.uuidString).wav"
            take.audioFileName = name
            take.writtenIn = 0.3
            try FileManager.default.linkItem(at: voice, to: audio.appending(path: name))
            takes.append(take)
        }
        if withTheHour {
            for (offset, id) in [hour, hourInParagraphs].enumerated() {
                let heard = (0..<9_000).map { _ in Self.words(1, &luck) }
                let text = offset == 0 ? heard.joined(separator: " ")
                    : stride(from: 0, to: heard.count, by: 90).map { heard[$0..<min($0 + 90, heard.count)].joined(separator: " ") }
                        .joined(separator: "\n\n")
                let name = "\(id.uuidString).wav"
                try Self.sound(seconds: 3_600, to: audio.appending(path: name))
                let timed = heard.enumerated().map { TimedWord(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }
                try JSONEncoder().encode(timed).write(to: times.appending(path: "\(id.uuidString).json"))
                takes.append(Take(
                    id: id, recordedAt: now.addingTimeInterval(Double(offset)), duration: 3_600, text: text,
                    state: .written, audioFileName: name, source: .file
                ))
            }
        }
        try JSONEncoder.takes.encode(takes).write(to: root.appending(path: "takes.json"))
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    /// The same words in every run.
    struct Luck: RandomNumberGenerator {
        var seed: UInt64
        init(seed: UInt64) { self.seed = seed }
        mutating func next() -> UInt64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return seed >> 33
        }
    }

    private static let vocabulary = """
    the a we it is in on for with about river forest morning kitchen window letter table small quiet bright yellow \
    meeting plan budget Tuesday number answer question people walk talk listen record remember write open close long \
    short maybe before after between because however together somewhere тишина утро дорога окно письмо вопрос
    """.split(separator: " ").map(String.init)

    static func words(_ count: Int, _ luck: inout Luck) -> String {
        (0..<count).map { index in
            let word = vocabulary[Int(luck.next() % UInt64(vocabulary.count))]
            return index % 11 == 10 ? word + "." : word
        }.joined(separator: " ")
    }

    /// A file that plays. Without samples it is not heard and takes no room:
    /// the end of it is never written.
    private static func sound(seconds: Int, to url: URL, samples: [Int16] = []) throws {
        let bytes = seconds * 16_000 * 2
        var head = Data()
        func put(_ text: String) { head.append(Data(text.utf8)) }
        func put32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { head.append(contentsOf: $0) } }
        func put16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { head.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + bytes); put("WAVEfmt "); put32(16); put16(1); put16(1)
        put32(16_000); put32(32_000); put16(2); put16(16); put("data"); put32(bytes)
        samples.withUnsafeBytes { head.append(contentsOf: $0) }
        try head.write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(44 + bytes))
        try file.close()
    }
}

// MARK: - The app without its model

@MainActor
struct SpeedRig {
    let store: TakeStore
    let dictation: Dictation
    let words: WordBook
    let diarization = DiarizationSetup(store: nil, byteCount: 0)
    let setup = ModelSetup(store: nil, byteCount: 0)
    let devices: Devices
    private let book: DeviceBook

    init(store: TakeStore) {
        self.store = store
        let recorder = FakeRecorder()
        // Three seconds of speech, a twelfth of a second at a time.
        recorder.heard = (0..<36).map { _ in speech(seconds: 1.0 / 12) }
        dictation = Dictation(
            store: store,
            writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())),
            recorder: recorder, liveActivity: nil,
            defaults: UserDefaults(suiteName: "speed-\(UUID().uuidString)")!,
            keyboardContainer: store.root.appending(path: "group", directoryHint: .isDirectory),
            spotlight: FakeSpotlight().shelf,
            oldVault: store.root.appending(path: "vault", directoryHint: .isDirectory),
            autoCopy: { _ in }
        )
        words = WordBook(fileURL: store.root.appending(path: "words.json"))
        dictation.learn(words.entries, snippets: words.snippets)
        book = DeviceBook(words: words, dictation: dictation)
        devices = Devices(fileURL: store.root.appending(path: "devices.json"), name: "Test", kind: "iphone", book: book) { _ in
            throw CocoaError(.featureUnsupported)
        }
    }

    var numbers: RambleStatsSnapshot {
        var numbers = RambleStatsSnapshot()
        for take in store.takes {
            numbers.add(RambleTakeMetrics(wordCount: take.wordCount, audioSeconds: take.duration, recordedAt: take.recordedAt))
        }
        return numbers
    }

    func openModel() { Stage.wait { [dictation, store] in await dictation.modelBecameReady(at: store.root) } }

    func dress(_ view: some View) -> some View {
        view.environment(setup).environment(diarization).environment(dictation)
            .environment(store).environment(words).environment(devices).environment(HomeKeys())
    }
}

// MARK: - Pictures

/// A picture of a view. The processor draws it, as it draws the picture of the
/// year: `ImageRenderer.cgImage` asks the Mac's graphics, and those give nothing
/// when they don't answer within two seconds, as on a busy machine.
@MainActor
func picture(of view: some View, scale: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws -> CGImage {
    var image: CGImage?
    ImageRenderer(content: view).render(rasterizationScale: scale) { size, draw in
        guard let colours = CGColorSpace(name: CGColorSpace.sRGB), let sheet = CGContext(
            data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
            bitsPerComponent: 8, bytesPerRow: 0, space: colours, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        sheet.scaleBy(x: scale, y: scale)
        draw(sheet)
        image = sheet.makeImage()
    }
    return try XCTUnwrap(image, file: file, line: line)
}

// MARK: - The clock

/// A window of an iPhone's size, and the time the main thread spends on it.
@MainActor
final class Stage {
    private var window: UIWindow?

    func show(_ view: some View) {
        func scene() -> UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }
        // On a busy machine the tests can begin before the app has its window.
        Self.run(until: { scene()?.windows.isEmpty == false })
        guard let scene = scene() else {
            return XCTFail("the app under test has no window")
        }
        // The app's own page behind it would draw too.
        scene.windows.forEach { $0.isHidden = true }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        self.window = window
        draw()
    }

    func draw() {
        window?.layoutIfNeeded()
        CATransaction.flush()
    }

    func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        Self.run(0.2)
    }

    /// The largest view of a kind on the page.
    func find<Kind: UIView>(_ kind: Kind.Type) -> Kind? {
        var found: [Kind] = []
        func look(_ view: UIView) {
            if let view = view as? Kind { found.append(view) }
            view.subviews.forEach(look)
        }
        window.map { look($0) }
        return found.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// Waits until a page that scrolls has stood still for half a second, a
    /// second at least. A Mac with other work takes longer than a second, and
    /// a page that keeps the main thread busy does not stand still yet.
    @discardableResult
    func settle(atMost limit: TimeInterval = 20) -> TimeInterval {
        let began = Date.now
        var stood = began, looked = began, last: [CGFloat] = []
        Self.run(until: {
            let scroll = find(UIScrollView.self)
            let seen = scroll?.layer.presentation()?.bounds ?? .zero
            let now = [
                seen.minY, seen.height, scroll?.bounds.height ?? 0,
                scroll?.contentOffset.y ?? 0, scroll?.contentSize.height ?? 0,
            ]
            if now != last || Date.now.timeIntervalSince(looked) > 0.1 { (last, stood) = (now, .now) }
            looked = .now
            return Date.now.timeIntervalSince(began) > 1 && Date.now.timeIntervalSince(stood) > 0.5
        }, limit)
        return stood.timeIntervalSince(began)
    }

    /// One pass of the main thread at a time, so the longest one is known.
    @discardableResult
    static func run(until done: () -> Bool = { false }, _ limit: TimeInterval = 20) -> TimeInterval {
        var longest = 0.0
        let end = Date.now.addingTimeInterval(limit)
        while !done(), Date.now < end {
            let before = cpu()
            CFRunLoopRunInMode(.defaultMode, 0.002, true)
            longest = max(longest, cpu() - before)
        }
        return longest
    }

    static func run(_ seconds: TimeInterval) { run(until: { false }, seconds) }

    static func wait(_ work: @escaping @MainActor () async -> Void) {
        var done = false
        Task { await work(); done = true }
        run(until: { done })
    }

    /// Seconds of processor time the main thread has used.
    static func cpu() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    /// The work, then `settling` seconds of whatever it left to do. `per`
    /// divides what goes on all the time.
    static func report(
        _ name: String, _ count: Int, settling: TimeInterval = 0, per: Double = 1, _ work: () -> Void
    ) {
        Drawn.startOver()
        let cpu = cpu(), wall = Date.now
        work()
        let first = Self.cpu() - cpu, took = Date.now.timeIntervalSince(wall)
        let longest = settling > 0 ? run(until: { false }, settling) : 0
        line(name, count, main: (Self.cpu() - cpu) / per, longest: max(first, longest), wall: took)
    }

    /// The same small step many times: the middle, and the worst twentieth.
    static func frames(_ name: String, _ count: Int, frames: Int, _ step: (Int) -> Void) {
        Drawn.startOver()
        var costs: [TimeInterval] = []
        for index in 0..<frames {
            let before = cpu()
            step(index)
            CFRunLoopRunInMode(.defaultMode, 0.002, true)
            costs.append(cpu() - before)
        }
        costs.sort()
        line(name, count, main: costs[frames / 2], longest: costs[frames - 1], wall: costs[frames * 95 / 100])
    }

    private static func line(_ name: String, _ count: Int, main: TimeInterval, longest: TimeInterval, wall: TimeInterval) {
        func ms(_ value: TimeInterval) -> String { String(format: "%.1f", value * 1_000) }
        let drawn = Drawn.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print("SPEED|\(name)|\(count)|\(ms(main))|\(ms(longest))|\(ms(wall))|\(drawn)")
    }
}
