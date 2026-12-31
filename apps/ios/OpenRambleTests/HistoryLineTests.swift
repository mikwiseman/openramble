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
        XCTAssertNil(store.lineSound(of: Take(duration: 2, state: .written, audioFileName: "a.wav")), "no words")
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

    /// One layout sets the row now. It was `ViewThatFits` over a stack for each
    /// of the two ways, and nothing may stand elsewhere: with a short time and a
    /// long one, with flags and without, in a narrow row, in large letters, and
    /// from right to left.
    func testATimeItsLineAndItsFlagsStandWhereTheyStood() async throws {
        let sound = store.audioFolder.appending(path: "a.wav")
        try writeTone(to: sound, seconds: 9)
        let morning = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 9, minute: 5)))
        var takes: [Take] = []
        for (seconds, flags) in [(2, 0), (58, 1), (3_700, 0), (2, 12), (3_700, 12)] {
            var take = Take(recordedAt: morning, duration: TimeInterval(seconds), text: "So.", state: .written, audioFileName: "a.wav")
            if flags > 0 { take.momentFlags = (0..<flags).map { MomentFlag(offsetSeconds: Double($0)) } }
            _ = await LineShelf.shared.wind(of: take.id, in: sound)
            takes.append(take)
        }
        func look(_ size: DynamicTypeSize, _ direction: LayoutDirection, _ width: CGFloat, _ row: @escaping (Take) -> some View) throws -> CGImage {
            let stage = Stage()
            defer { stage.close() }
            stage.show(ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(takes) { row($0).border(.red, width: 1).frame(width: width, alignment: .leading) }
                }
            }.environment(\.dynamicTypeSize, size).environment(\.layoutDirection, direction))
            Stage.run(0.2)
            return try XCTUnwrap(stage.picture())
        }
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility2, .accessibility5] {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                for width in [361, 215] as [CGFloat] {
                    let before = try look(size, direction, width) { OldHistoryLine(take: $0, sound: sound) }
                    let now = try look(size, direction, width) { HistoryLine(take: $0, sound: sound, newest: NewestLine()) }
                    if let difference = StaysFastTakeTests.difference(before, now) {
                        XCTFail("\(size) \(direction) \(width): \(difference)")
                        for (name, picture) in [("before", before), ("now", now)] {
                            let attached = XCTAttachment(image: UIImage(cgImage: picture))
                            attached.name = "\(size) \(direction) \(Int(width)) \(name)"
                            attached.lifetime = .keepAlways
                            add(attached)
                        }
                    }
                }
            }
        }
    }

    // MARK: The line of an opened dictation

    func testAtRestNothingOfASoundIsHeard() {
        XCTAssertNil(TakeLine.share(of: nil, in: 20))
        XCTAssertEqual(TakeLine.share(of: 0, in: 20), 0)
        XCTAssertEqual(TakeLine.share(of: 5, in: 20), 0.25)
        XCTAssertEqual(TakeLine.share(of: 21, in: 20), 1)
        XCTAssertEqual(TakeLine.share(of: 3, in: 0), 0, "a sound whose length is not known")
    }

    /// The simulator plays into nothing: what is asked here is where the sound is.
    func testAPlaceOnTheLineIsAPlaceInTheSound() throws {
        let file = root.appending(path: "a.wav")
        try writeTone(to: file, seconds: 8)
        let player = AudioPlayer()
        defer { player.stop() }
        XCTAssertNil(player.now)
        XCTAssertNil(player.length)

        player.play(file, from: 0.25 * 8)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(try XCTUnwrap(player.length), 8, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(player.now), 2, accuracy: 0.5)
        player.pause()
        XCTAssertEqual(try XCTUnwrap(TakeLine.share(of: player.now, in: 8)), 0.25, accuracy: 0.07)
        player.play(file, from: 8)
        XCTAssertLessThan(try XCTUnwrap(player.now), 8, "the very end plays the last moment")
        player.stop()
        XCTAssertNil(player.now, "at rest again")
        XCTAssertNil(player.length)
    }

    /// VoiceOver moves the place in steps.
    func testMovingThePlaceDoesNotStartTheSound() throws {
        let file = root.appending(path: "a.wav")
        try writeTone(to: file, seconds: 8)
        let player = AudioPlayer()
        defer { player.stop() }
        player.move(file, to: 5)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, 5)
        XCTAssertEqual(try XCTUnwrap(player.now), 5, accuracy: 0.01)
        player.move(file, to: -3)
        XCTAssertEqual(player.position, 0)
        player.toggle(file)
        XCTAssertTrue(player.isPlaying, "Play goes on from there")
        player.move(file, to: 6)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(try XCTUnwrap(player.now), 6, accuracy: 0.5)
    }

    func testAPlaceOnTheLineOutlivesATappedWord() async throws {
        let file = root.appending(path: "a.wav")
        try writeTone(to: file, seconds: 8)
        let player = AudioPlayer()
        defer { player.stop() }
        player.playSlice(file, range: 1..<1.1)
        player.play(file, from: 3)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(player.isPlaying, "the end of the word does not stop it")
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
        // In half decibels. An .aac file begins with the silence its packer
        // needs, 88 milliseconds of it, so there every moment comes that much later.
        for (name, most) in [("watch.aac", 8), ("other.m4a", 2)] {
            let file = try write(samples, as: name, settings: compressed)
            XCTAssertNil(ReedLine.wind(of: file), "it is no WAV file")
            let there = try XCTUnwrap(SoundFile.wind(of: file), name)
            XCTAssertEqual(there.count, wind.count, accuracy: 1, name)
            // Moments with a voice before and after them.
            let inside = wind.indices.dropFirst().dropLast().filter { at in
                there.indices.contains(at + 1) && wind[at - 1...at + 1].allSatisfy { $0 < 100 }
            }
            let apart = inside.map { abs(Int(wind[$0]) - Int(there[$0])) }.max()
            let reeds = ReedLine(wind: wind).reeds, others = ReedLine(wind: there).reeds
            let lengths = zip(reeds, others).map { abs($0.length - $1.length) }
            XCTAssertGreaterThan(inside.count, 20, name)
            XCTAssertLessThanOrEqual(try XCTUnwrap(apart), most, name)
            // Each of the two phrases has two ends.
            XCTAssertLessThanOrEqual(lengths.filter { $0 > 2 }.count, 4, name)
        }
    }

    /// Of a long one only a part of each moment is heard.
    func testALongFileLeavesALineToo() throws {
        let phrases = spoken(rate: 24_000)
        let file = try write((0..<30).flatMap { _ in phrases }, as: "long.m4a", settings: compressed)
        let wind = try XCTUnwrap(SoundFile.wind(of: file))
        XCTAssertEqual(wind.count, 100)
        XCTAssertGreaterThan(Set(wind).count, 5)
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
        // One try is enough, also on a machine whose graphics are busy: the processor draws it.
        let shared = await NumbersView.shared(numbers, in: EnvironmentValues())
        let file = try XCTUnwrap(shared as? URL)
        let year = Calendar(identifier: .gregorian).component(.year, from: .now)
        XCTAssertEqual(file.lastPathComponent, "Ramble \(year).png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let about = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(about[kCGImagePropertyPixelWidth] as? Int, 2160)
        XCTAssertEqual(about[kCGImagePropertyPixelHeight] as? Int, 2700)
        let picture = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bytes = try XCTUnwrap(picture.dataProvider?.data as Data?), across = 1080 * picture.bitsPerPixel / 8
        let shades = Set((0..<270).map { bytes[$0 * 10 * picture.bytesPerRow + across] })
        XCTAssertGreaterThan(shades.count, 4, "there is a drawing on it")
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

/// What stands over the words of a dictation, as it was set before.
private struct OldHistoryLine: View {
    let take: Take
    let sound: URL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ZStack(alignment: .leadingFirstTextBaseline) {
                    time(Take.usualMeta).hidden()
                    time(take.meta)
                }
                .fixedSize()
                LineSignature(id: take.id, file: sound)
                    .frame(minWidth: LineView.least(), idealWidth: LineView.least(), maxWidth: .infinity)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                flags.fixedSize()
            }
            HStack(spacing: 6) {
                time(take.meta)
                flags
            }
        }
    }

    private func time(_ meta: String) -> some View {
        Text(meta)
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.grey)
    }

    @ViewBuilder private var flags: some View {
        if let count = take.momentFlags?.count, count > 0 {
            HStack(spacing: 2) {
                Image(systemName: "flag.fill")
                    .font(.caption2)
                Text(verbatim: count.formatted())
                    .typeset(Bauspiel.Typography.meta)
            }
            .foregroundStyle(Bauspiel.Palette.ink)
        }
    }
}
