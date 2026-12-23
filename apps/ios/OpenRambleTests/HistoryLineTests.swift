import AVFoundation
import DictationCore
import ImageIO
import SwiftUI
import XCTest
@testable import OpenRamble

/// The line a dictation leaves in History, and the picture of a year that the
/// page of numbers gives away.
@MainActor
final class HistoryLineTests: XCTestCase {
    private var root: URL!
    private var store: TakeStore!

    override func setUp() async throws {
        root = URL.temporaryDirectory.appending(path: "lines-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = TakeStore(root: root)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    private func take(_ state: Take.State, sound: String? = "a.wav") -> Take {
        Take(duration: 2, text: state == .written ? "So, about Tuesday." : "", state: state, audioFileName: sound)
    }

    func testOnlyWrittenWordsWithASoundLeaveALine() throws {
        XCTAssertNil(store.lineSound(of: take(.written)), "its file is gone")
        try writeTone(to: store.audioFolder.appending(path: "a.wav"), seconds: 2)
        XCTAssertEqual(store.lineSound(of: take(.written))?.lastPathComponent, "a.wav")
        XCTAssertNil(store.lineSound(of: take(.written, sound: nil)))
        for state in [Take.State.writing, .silent, .failed("full")] {
            XCTAssertNil(store.lineSound(of: take(state)), "\(state)")
        }
    }

    /// It grows where it is seen first, and scrolling back does not repeat it.
    func testTheLineOfADictationThatJustEndedGrowsOnce() {
        let newest = NewestLine()
        let one = UUID(), two = UUID()
        XCTAssertFalse(newest.claim(one))
        newest.expect(one)
        XCTAssertFalse(newest.claim(two))
        XCTAssertTrue(newest.claim(one))
        XCTAssertFalse(newest.claim(one))
        newest.expect(one)
        newest.expect(two)
        XCTAssertFalse(newest.claim(one), "the next one has taken its place")
        XCTAssertTrue(newest.claim(two))
    }

    /// Every line of the list begins where the longest usual time ends.
    func testTheEdgeOfTheLinesIsATimeInThePersonsOwnWay() {
        XCTAssertEqual(Take.usualMeta.count, Take(
            recordedAt: Calendar.current.date(bySettingHour: 22, minute: 41, second: 0, of: .now)!, duration: 45, state: .written
        ).meta.count)
    }

    // MARK: What the sounds of an iPhone are kept as

    /// Two phrases with a pause between them.
    private func spoken(rate: Double) -> [Float] {
        let seconds = 6.0
        return (0..<Int(rate * seconds)).map { at in
            let time = Double(at) / rate
            var loud = 0.0
            if time < 2 { loud = 0.05 + 0.1 * time }
            if time > 3.2 { loud = 0.82 - 0.1 * time }
            let wave: Double = sin(time * 1382.3)
            return Float(loud * wave)
        }
    }

    private func write(_ samples: [Float], as name: String, settings: [String: Any]) throws -> URL {
        let url = root.appending(path: name)
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for (at, sample) in samples.enumerated() { buffer.floatChannelData![0][at] = sample }
            try file.write(from: buffer)
        }
        return url
    }

    /// As the watch records it, and as another app would send it.
    private let compressed: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
    ]

    func testADictationFromTheWatchAndAFileLeaveTheLineOfTheirSound() throws {
        let samples = spoken(rate: 24_000)
        let plain = try write(samples, as: "a.wav", settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        let wind = try XCTUnwrap(ReedLine.wind(of: plain))
        XCTAssertEqual(wind.count, ReedLine.reeds(in: 6))
        XCTAssertLessThan(try XCTUnwrap(wind.min()), 20)
        for name in ["watch.aac", "other.m4a"] {
            let file = try write(samples, as: name, settings: compressed)
            XCTAssertNil(ReedLine.wind(of: file), "it is no WAV file")
            let there = try XCTUnwrap(SoundFile.wind(of: file), name)
            XCTAssertEqual(there.count, wind.count, accuracy: 1, name)
            // Packing changes silence most, and there every line is a stub.
            let reeds = ReedLine(wind: wind).reeds, others = ReedLine(wind: there).reeds
            let gusts: [Double] = zip(reeds, others).map { abs($0.length - $1.length) }
            let loud = zip(wind, there).filter { $0.0 < 100 }
            let far: [Int] = loud.map { abs(Int($0.0) - Int($0.1)) }
            print("\(name): half decibels apart, at most \(far.max() ?? 0), points at most \(gusts.max() ?? 0)")
            XCTAssertLessThan(gusts.reduce(0, +) / Double(gusts.count), 1, name)
        }
    }

    func testAnHourFromAFileIsMeasuredAtOnce() throws {
        // Ten minutes are enough to hear only a part of each moment.
        let minute = spoken(rate: 24_000)
        let samples = (0..<100).flatMap { _ in minute }
        let file = try write(samples, as: "long.m4a", settings: compressed)
        let begin = ContinuousClock.now
        XCTAssertEqual(SoundFile.wind(of: file)?.count, 100)
        print("ten minutes of a file: \(ContinuousClock.now - begin)")
    }

    func testWhatIsNoSoundLeavesNoLine() throws {
        let text = root.appending(path: "notes.m4a")
        try Data("not a sound".utf8).write(to: text)
        XCTAssertNil(SoundFile.wind(of: text))
        XCTAssertNil(SoundFile.wind(of: root.appending(path: "missing.aac")))
    }

    /// A sound is heard once, and again when it has changed.
    func testTheShelfKeepsALineUntilItsSoundChanges() async throws {
        let shelf = LineShelf()
        let id = UUID(), file = root.appending(path: "a.wav")
        XCTAssertNil(shelf.known(id))
        try writeTone(to: file, seconds: 2)
        let short = await shelf.wind(of: id, in: file)
        XCTAssertEqual(short?.count, ReedLine.reeds(in: 2))
        XCTAssertEqual(shelf.known(id), short)
        try writeTone(to: file, seconds: 9)
        let long = await shelf.wind(of: id, in: file)
        XCTAssertEqual(long?.count, ReedLine.reeds(in: 9))
        try FileManager.default.removeItem(at: file)
        let gone = await shelf.wind(of: id, in: file)
        XCTAssertNil(gone)
        XCTAssertNil(shelf.known(id))
    }

    // MARK: The picture of the year

    private var numbers: RambleNumbers {
        var stats = RambleStatsSnapshot()
        for ago in 0..<200 where ago % 6 != 0 {
            let day = Date.now.addingTimeInterval(Double(-ago) * 86_400)
            for take in 0...(ago % 4) {
                stats.add(.init(wordCount: 20 + (ago * 37 + take * 91) % 160, audioSeconds: 60, recordedAt: day))
            }
        }
        return RambleNumbers(stats)
    }

    func testTheYearIsSharedAsAPictureWithItsYearInTheName() async throws {
        let numbers = numbers
        let shared = await NumbersView.shared(numbers, in: EnvironmentValues())
        let file = try XCTUnwrap(shared as? URL)
        let year = Calendar(identifier: .gregorian).component(.year, from: .now)
        XCTAssertEqual(file.lastPathComponent, "Ramble \(year).png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let about = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(about[kCGImagePropertyPixelWidth] as? Int, 2160)
        XCTAssertEqual(about[kCGImagePropertyPixelHeight] as? Int, 2700)
        let attached = XCTAttachment(contentsOfFile: file)
        attached.lifetime = .keepAlways
        add(attached)
    }

    /// Nothing was said yet, so there is no picture: what goes out is a sentence.
    func testWithoutAPictureTheWordsAreShared() async {
        let shared = await NumbersView.shared(RambleNumbers(RambleStatsSnapshot()), in: EnvironmentValues())
        XCTAssertEqual(shared as? String, "\(NumbersPage.count(0)), ramble.is")
    }
}
