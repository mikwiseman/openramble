import AppKit
import os
import WebKit
import XCTest
@testable import VoicesMac

/// The app's own pages in its own window, with a made-up microphone. What the
/// person sends is taken in by the tool on the other Mac.
@MainActor
final class ShellTests: XCTestCase {
    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    private var work: URL!
    private var store: UUID!

    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory.appending(path: "voices-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work.appending(path: "Downloads"), withIntermediateDirectories: true)
        let someone = ["who": "Test, 1 Street", "name": "Test", "contact": "a@b.example", "country": "in Nowhere"]
        let place = work.appending(path: "place.json")
        try JSONSerialization.data(withJSONObject: ["play": "voices.example/play", "ru": someone, "en": someone]).write(to: place)
        try run("node", Self.repository.appending(path: "web/voices/lay.mjs").path, work.appending(path: "pages").path, place.path)
        store = UUID()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: work)
    }

    func testFromTheSignatureToTheOtherMac() async throws {
        let ear = PretendEar()
        var person = open(ear)
        let spoken = try await person.talks { ear.said }
        XCTAssertEqual(ear.opened, 1)
        XCTAssertFalse(ear.isOpen, "the microphone is off when nobody records")

        // The app is closed and opened again: what was said is still there.
        person.closes()
        person = open(ear)
        try await person.press("My voice")
        try await person.press("Send")
        try await person.signs()
        try await person.sees("any way you like")
        // The menu is closed the first time.
        person.answer = nil
        try await person.press("Send")
        try await person.gives(1)
        person.answer = "share"
        try await person.press("Send")
        try await person.sees("Thank you, this helps a lot.")
        XCTAssertEqual(person.given.map(\.lastPathComponent).count, 2)
        XCTAssertEqual(person.saveWords, "Save the file")

        try FileManager.default.copyItem(at: person.given[1], to: work.appending(path: "Downloads/\(person.given[1].lastPathComponent)"))
        let said = try run("python3", "-B", Self.repository.appending(path: "web/voices/mac/voices.py").path, "--folder", work.appending(path: "box").path, "receive", "--downloads", work.appending(path: "Downloads").path)
        XCTAssertTrue(said.hasPrefix("001, Anna Example: 1 new recordings"), said)

        let folder = work.appending(path: "box/recordings/001")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let letter = try XCTUnwrap(names.first { $0.hasSuffix(".json") })
        let take = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: letter))) as? [String: Any])
        XCTAssertEqual(take["app"] as? String, "mac")
        XCTAssertEqual(take["channels"] as? Int, 3)
        XCTAssertEqual(take["bits"] as? Int, 24)
        XCTAssertFalse(try XCTUnwrap(take["model"] as? String).isEmpty)

        // The second microphone counts its samples: not one is missing, each stands in its own place, and
        // all of the talk is there, from when the page listened to when the button was pressed.
        let sound = try Data(contentsOf: folder.appending(path: letter.replacingOccurrences(of: ".json", with: ".wav"))).dropFirst(44)
        let counted = stride(from: sound.startIndex + 3, to: sound.endIndex, by: 9).map { Int(sound[$0]) | Int(sound[$0 + 1]) << 8 | Int(sound[$0 + 2]) << 16 }
        let (first, last) = try (XCTUnwrap(counted.first), XCTUnwrap(counted.last))
        XCTAssertTrue(first <= spoken.lowerBound && last >= spoken.upperBound, "\(spoken) was said, and \(first) to \(last) is there")
        XCTAssertNil(zip(counted, counted.dropFirst()).first { $1 != $0 + 1 }.map { "\($0)" })
        person.closes()
    }

    /// The whisper round: another page, another paper, and a film that lies in the right place beside the sound.
    func testTheRoundFilmsWhatItHears() async throws {
        let (ear, eye) = (PretendEar(), PretendEye())
        let person = open(ear, eye)
        try await person.press("Begin")
        try await person.agrees()
        try await person.sees("I can’t see your face yet.")
        XCTAssertTrue(ear.isOpen && eye.isOpen)
        eye.isFaceThere = true
        try await person.press("I’m ready")
        try await person.records()
        // The made-up microphones hear a tone, which is a voice, and the first page is read aloud. It takes 20 seconds at least.
        try await Task.sleep(for: .seconds(21))
        try await person.press("Next")
        try await person.sees("2 of 13")
        let kept = try await person.js("""
            const keep = await import("/keep.js");
            const [take] = await keep.takes();
            const film = new TextDecoder().decode(await keep.film(take.id));
            const [sound] = await keep.pieces(take.id);
            const second = sound[3] | (sound[4] << 8) | (sound[5] << 16);
            return { ...take.film, words: film, first: second / take.rate, channels: take.channels };
            """)
        let take = try XCTUnwrap(kept as? [String: Any])
        XCTAssertEqual(take["words"] as? String, "a film")
        XCTAssertEqual(take["channels"] as? Int, 3)
        XCTAssertEqual(take["faces"] as? Double, 1)
        // The second microphone counts its samples, so the first one of the take says when it was heard. The film
        // knows its first picture by the Mac's clock. Both have to mean the same moment.
        let first = try XCTUnwrap(take["first"] as? Double)
        let began = try XCTUnwrap(take["began"] as? Double)
        let isAt = try XCTUnwrap(eye.began) - XCTUnwrap(ear.began)
        XCTAssertEqual(first + began, isAt, accuracy: 0.03)
        XCTAssertFalse(try FileManager.default.fileExists(atPath: XCTUnwrap(eye.file).path), "the page has the film, and the app keeps none")

        try await person.press("Stop")
        try await person.sees("A break.")
        XCTAssertFalse(ear.isOpen || eye.isOpen)
        eye.trouble = .notAllowed
        try await person.press("Go on")
        try await person.sees("The Mac doesn’t let the app see you.")
        XCTAssertFalse(ear.isOpen, "without the camera nobody listens either")
        person.closes()
    }

    func testAMicrophoneThatIsRefusedOrGoesAway() async throws {
        let ear = PretendEar()
        let person = open(ear)
        ear.trouble = .notAllowed
        try await person.press("Just talk")
        try await person.press("Talk")
        try await person.sees("Your Mac blocks the microphone.")
        ear.trouble = .notFound
        try await person.press("Try again")
        try await person.press("Talk")
        try await person.sees("No microphone was found.")
        ear.trouble = nil
        try await person.press("Try again")
        try await person.press("Talk")
        try await person.finds("Done")
        ear.lose()
        try await person.sees("Paused")
        XCTAssertFalse(ear.isOpen)
        try await person.press("Continue")
        try await person.press("Talk")
        try await person.finds("Done")
        person.closes()
    }

    func testTheWindowReachesNothingButItsOwnFiles() async throws {
        let person = open(PretendEar())
        try await person.finds("Play")
        let facts = try await person.js("return [isSecureContext, typeof crypto.randomUUID, typeof indexedDB.open, typeof navigator.locks?.request].join()") as? String
        XCTAssertEqual(facts, "true,function,function,function")
        for address in ["https://example.com/", "http://127.0.0.1:9/", "file:///etc/hosts"] {
            let got = try await person.js("return fetch(address).then(() => 'reached', () => 'refused')", ["address": address]) as? String
            XCTAssertEqual(got, "refused", address)
        }
        for path in ["/..%2fplace.json", "/ear", "/film", "/sounds"] {
            let got = try await person.js("return fetch(path).then((answer) => answer.status)", ["path": path]) as? Int
            XCTAssertEqual(got, 404, path)
        }
        _ = try await person.js("location.href = 'https://example.com/'")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(person.shell.view.url, Pages.address)
        person.closes()
    }

    /// Music is asked for in parts, and has to be found again at any place.
    func testMusicPlaysFromTheAppsOwnFiles() async throws {
        var wave = Data("RIFF".utf8)
        func add(_ numbers: [(UInt32, Int)]) { for (number, bytes) in numbers { for byte in 0 ..< bytes { wave.append(UInt8(truncatingIfNeeded: number >> (8 * byte))) } } }
        let bytes = 60 * 16_000 * 2
        add([(UInt32(36 + bytes), 4)])
        wave.append(Data("WAVEfmt ".utf8))
        add([(16, 4), (1, 2), (1, 2), (16_000, 4), (32_000, 4), (2, 2), (16, 2)])
        wave.append(Data("data".utf8))
        add([(UInt32(bytes), 4)])
        wave.append(Data(count: bytes))
        try wave.write(to: work.appending(path: "pages/sounds/made-up.wav"))
        let person = open(PretendEar())
        try await person.finds("Play")
        let place = try await person.js("""
            const audio = new Audio("./sounds/made-up.wav");
            const until = (name) => new Promise((done, broken) => { audio.addEventListener(name, done, { once: true }); audio.addEventListener("error", () => broken(new Error(audio.error?.message)), { once: true }); });
            await Promise.all([until("canplay"), audio.load()]);
            const sought = until("seeked");
            audio.currentTime = 40;
            await sought;
            return `${Math.round(audio.duration)} ${Math.round(audio.currentTime)}`;
            """) as? String
        XCTAssertEqual(place, "60 40")
        person.closes()
    }

    /// A second press on "Send" asks for the same file again. Neither of the two may wait for ever.
    func testAFileThatNeverComesIsNotWaitedFor() async throws {
        let person = open(PretendEar())
        try await person.finds("Play")
        let said = try await person.js("""
            const ask = (what) => webkit.messageHandlers.voices.postMessage(what);
            const [one, two] = [1, 2].map(() => ask({ ask: "share", name: "nothing.zip", save: "" }));
            const first = await one;
            await ask({ ask: "forget" });
            return [first, await two].join();
            """) as? String
        XCTAssertEqual(said, "failed,failed")
        person.closes()
    }

    func testAGapInTheSoundIsNoticed() {
        var row = Row()
        XCTAssertTrue(row.follows(at: 1_000, frames: 512))
        XCTAssertTrue(row.follows(at: 1_512, frames: 480))
        XCTAssertTrue(row.follows(at: 1_992, frames: 480))
        XCTAssertFalse(row.follows(at: 2_952, frames: 480), "one piece was left out")
    }

    func testPartsOfAFile() {
        XCTAssertEqual(Pages.part("bytes=0-1", of: 10), 0 ..< 2)
        XCTAssertEqual(Pages.part("bytes=4-", of: 10), 4 ..< 10)
        XCTAssertEqual(Pages.part("bytes=4-99", of: 10), 4 ..< 10)
        XCTAssertNil(Pages.part("bytes=10-", of: 10))
        XCTAssertNil(Pages.part("lines=1-2", of: 10))
    }

    func testSamplesStandSideBySide() {
        XCTAssertEqual([UInt8](packed([[0, 1], [-1, -2], [0.5, 1 / 8_388_608]])), [0, 0, 0, 0, 0, 128, 0, 0, 64, 255, 255, 127, 0, 0, 128, 1, 0, 0])
    }

    func testASavedFileReplacesNothing() throws {
        let file = work.appending(path: "ramble-voice-1.zip")
        try Data("new".utf8).write(to: file)
        try Data("old".utf8).write(to: work.appending(path: "Downloads/ramble-voice-1.zip"))
        XCTAssertTrue(ShareMenu.save(file, into: work.appending(path: "Downloads"), shows: false))
        XCTAssertEqual(try String(contentsOf: work.appending(path: "Downloads/ramble-voice-1.zip"), encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: work.appending(path: "Downloads/ramble-voice-1 (2).zip"), encoding: .utf8), "new")
        XCTAssertFalse(ShareMenu.save(file, into: work.appending(path: "nowhere"), shows: false))
    }

    // MARK: -

    private func open(_ ear: PretendEar, _ eye: PretendEye? = nil) -> Person {
        Person(pages: work.appending(path: "pages"), ear: ear, eye: eye, store: WKWebsiteDataStore(forIdentifier: store))
    }

    @discardableResult
    private func run(_ words: String...) throws -> String {
        let (process, pipe) = (Process(), Pipe())
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = words
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, said)
        return said
    }
}

/// Somebody in front of the window.
@MainActor
private final class Person {
    let shell: Shell
    /// How the share menu ends.
    var answer: String? {
        get { gifts.answer }
        set { gifts.answer = newValue }
    }
    var given: [URL] { gifts.files }
    var saveWords: String { gifts.words }
    private let gifts = Gifts()
    private let window: NSWindow

    private final class Gifts {
        var answer: String? = "share"
        var files: [URL] = []
        var words = ""
    }

    init(pages: URL, ear: PretendEar, eye: PretendEye?, store: WKWebsiteDataStore) {
        shell = Shell(pages: pages, ear: ear, eye: eye, give: { [gifts] file, words, _ in
            gifts.files.append(file)
            gifts.words = words
            return gifts.answer
        }, store: store)
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = shell.view
        // A page that isn't on the screen is put to sleep.
        window.orderFrontRegardless()
    }

    func closes() {
        shell.hush()
        window.close()
    }

    func js(_ body: String, _ values: [String: Any] = [:]) async throws -> Any? {
        try await shell.view.callAsyncJavaScript(body, arguments: values, in: nil, contentWorld: .page)
    }

    private func until(_ what: String, _ body: String, _ values: [String: Any] = [:]) async throws {
        for _ in 0 ..< 200 {
            if (try? await js(body, values)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        let page = try? await js("return document.body.innerText") as? String
        throw Missing(description: "no \(what) in 20 s. The page says: \(page ?? "nothing")")
    }
    struct Missing: Error, CustomStringConvertible { let description: String }

    func sees(_ words: String) async throws {
        try await until("'\(words)'", "return document.body.innerText.includes(words)", ["words": words])
    }

    /// Waits for a button, and presses it.
    func press(_ words: String) async throws { try await finds(words, presses: true) }

    func finds(_ words: String, presses: Bool = false) async throws {
        try await until("button '\(words)'", """
            const button = [...document.querySelectorAll("button")].find((one) => one.textContent.trim() === words && !one.disabled && one.getClientRects().length);
            if (presses) button?.click();
            return Boolean(button);
            """, ["words": words, "presses": presses])
    }

    func gives(_ files: Int) async throws {
        for _ in 0 ..< 200 where given.count < files { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(given.count, files)
    }

    func signs() async throws {
        // Made-up pointers can't be caught, and there is nothing between two of them.
        _ = try await js("SVGElement.prototype.setPointerCapture = () => {}")
        for paper in 1 ... 2 {
            try await until("paper \(paper)", """
                const [input, field] = [document.querySelector("input[name=name]"), document.querySelector(".sign-here svg")];
                if (!field || field.querySelector("path").getAttribute("d")) return false;
                input.value = "Anna Example";
                const { left, top } = field.getBoundingClientRect();
                const point = (name, step) => field.dispatchEvent(new PointerEvent(name, { bubbles: true, clientX: left + 50 + step * 8, clientY: top + 60 + 20 * Math.sin(step) }));
                point("pointerdown", 0);
                for (let step = 1; step < 20; step += 1) point("pointermove", step);
                point("pointerup", 20);
                document.querySelector(".signs .is-ink").click();
                return true;
                """)
        }
    }

    /// Signs the one paper of the whisper round.
    func agrees() async throws {
        try await until("paper", """
            const input = document.querySelector("input[name=name]");
            if (!input) return false;
            input.value = "Anna Example";
            document.querySelector("input[type=checkbox]").click();
            document.querySelector(".signs .is-ink").click();
            return true;
            """)
    }

    func records() async throws {
        try await until("red rim", "return Boolean(document.querySelector('.mirror.is-recorded'))")
    }

    /// Talks for a while. Gives what the ear counted meanwhile.
    func talks(_ count: () -> Int) async throws -> ClosedRange<Int> {
        try await press("Just talk")
        try await press("Talk")
        try await finds("Done")
        let began = count()
        try await Task.sleep(for: .seconds(3))
        let ended = count()
        try await press("Done")
        try await sees("That was good to hear.")
        return began ... ended
    }
}

/// Three quiet microphones. The first hears words with pauses, the second counts.
@MainActor
private final class PretendEar: Ear {
    var trouble: EarTrouble?
    private(set) var opened = 0
    private var timer: DispatchSourceTimer?
    private var lost: (@MainActor () -> Void)?
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var isOpen: Bool { timer != nil }
    /// When it was opened, by the Mac's own clock.
    private(set) var began: Double?
    /// So many samples came from each microphone since it was opened.
    var said: Int { count.withLock { $0 } }

    func open(hear: @escaping @Sendable (Data, Double) -> Void, lost: @escaping @MainActor () -> Void) async throws -> Shape {
        if let trouble { throw trouble }
        self.lost = lost
        opened += 1
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "pretend"))
        // A busy machine calls late, and a microphone loses nothing by that.
        let start = DispatchTime.now().uptimeNanoseconds
        began = Double(start) / 1e9
        count.withLock { $0 = 0 }
        timer.setEventHandler { @Sendable [count] in
            let due = Int((DispatchTime.now().uptimeNanoseconds - start) * 48 / 1_000_000)
            let times = count.withLock { at in
                defer { at = max(at, due) }
                return at ..< max(at, due)
            }
            guard !times.isEmpty else { return }
            hear(packed([
                times.map { Float($0 % 24_000 < 18_000 ? 0.01 : 0.00001) * sin(Float($0 % 24_000) / 20) },
                times.map { Float($0) / 8_388_608 },
                times.map { _ in 0 },
            ]), Double(start) / 1e9 + Double(times.lowerBound) / 48_000)
        }
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.resume()
        self.timer = timer
        return Shape(rate: 48_000, channels: 3, lift: 28)
    }

    func close() {
        timer?.cancel()
        timer = nil
        lost = nil
    }

    func lose() { lost?() }
}

/// A camera that sees one grey picture, and a film that is only a word.
@MainActor
private final class PretendEye: Eye {
    var trouble: EyeTrouble?
    var isFaceThere = false
    private(set) var isOpen = false
    /// When the film that runs or ran last began, by the Mac's own clock.
    private(set) var began: Double?
    private(set) var file: URL?

    private static let picture: Data = {
        let grey = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 6, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return grey?.representation(using: .jpeg, properties: [:]) ?? Data()
    }()

    var sight: Sight? { isOpen ? Sight(picture: Self.picture, isFaceThere: isFaceThere) : nil }

    func open(lost: @escaping @MainActor () -> Void) async throws {
        if let trouble { throw trouble }
        isOpen = true
    }

    func close() { isOpen = false }

    func film(into file: URL) throws {
        try Data("a film".utf8).write(to: file)
        (self.file, began) = (file, Double(DispatchTime.now().uptimeNanoseconds) / 1e9)
    }

    func cut() async throws -> Film {
        guard let file, let began else { throw EyeTrouble.broken }
        let seconds = Double(DispatchTime.now().uptimeNanoseconds) / 1e9 - began
        return Film(file: file, began: began, seconds: seconds, pictures: Int(seconds * 30), width: 640, height: 480, faces: 1)
    }
}
