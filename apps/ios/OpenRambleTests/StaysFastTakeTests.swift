import DictationCore
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// What must never become slow again on the page of a dictation. An hour of
/// speech is nine thousand words, and the page is told where the playback is
/// twenty times a second.
///
/// Each test counts what is drawn or how long the main thread is held, and
/// compares what the person sees with the simple way it was drawn before. So is
/// the time: seconds would say how fast the machine is that runs the test.
@MainActor
final class StaysFastTakeTests: XCTestCase {
    /// Seconds of the main thread for the words of an hour as they were drawn
    /// before, on this machine, in two seconds of the voice. That is five words,
    /// and each of them drew the whole hour: about two on a Mac of 2024.
    private static let before: TimeInterval = {
        var luck = Library.Luck(seed: 7)
        let stage = Stage(), voice = Voice()
        stage.show(OldReader(lines: Reading.lines(Library.words(9_000, &luck)), voice: voice, opensAt: nil))
        voice.spoken = 1_500
        stage.draw()
        Stage.run(1)
        let start = Stage.cpu()
        for word in 1_501...1_505 {
            voice.spoken = word
            stage.draw()
        }
        let seconds = Stage.cpu() - start
        stage.close()
        return seconds
    }()

    /// The first page a program opens also pays for what is done only once: it
    /// took twice as long as the next one. So one is opened before those that
    /// are measured.
    private static var hasOpenedOne = false
    private static func openOne() throws {
        guard !hasOpenedOne else { return }
        hasOpenedOne = true
        try Opened(\.hour).close()
    }

    /// The log says how much room is left, also on a machine nobody looks at.
    private func holds(
        _ seconds: TimeInterval, within share: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let limit = Self.before * share
        print(String(format: "ROOM|%@|%.3f s of %.3f|before %.3f", what, seconds, limit, Self.before))
        XCTAssertLessThan(seconds, limit, "seconds, \(what)", file: file, line: line)
    }

    // MARK: The clock

    func testThePageIsNotWorkedOutByTheClock() throws {
        let open = try Opened(\.hourInParagraphs) { rig, id in
            // The bar of flags shows where the playback is.
            _ = rig.dictation.addMomentFlag(to: id, at: 300, label: nil)
        }
        defer { open.close() }
        try open.play(from: 600)
        Drawn.startOver()
        Stage.run(2)
        XCTAssertLessThanOrEqual(Drawn.counts["take", default: 0], 2, "the page, in two seconds of playing")
        // Five words are spoken in two seconds, and each draws its paragraph.
        XCTAssertGreaterThanOrEqual(Drawn.counts["line", default: 0], 3, "the words still light up")
        XCTAssertLessThanOrEqual(Drawn.counts["line", default: 0], 10)
    }

    /// An hour without a pause is one paragraph. It held the main thread for a
    /// second to open and for every second it played.
    func testALongParagraphIsNotDrawnWhole() throws {
        try Self.openOne()
        Drawn.startOver()
        let open = try Opened(\.hour)
        defer { open.close() }
        holds(open.firstPicture, within: 0.25, "the first picture")
        // Each piece, and the ones in sight again when a word can be tapped.
        XCTAssertLessThan(Drawn.counts["line"] ?? 0, 150, "it is cut once, for the page's own width")
        try open.play(from: 600)
        Stage.run(1)
        let start = Stage.cpu()
        Stage.run(2)
        holds(Stage.cpu() - start, within: 0.2, "two seconds of playing")
    }

    /// An hour with ordinary pauses is a hundred paragraphs. All of them were
    /// drawn when the page opened, again when the times of the words were
    /// found, and those after the voice again when it was played: the page
    /// stood still for a quarter of a second each time.
    func testOnlyWhatIsNearTheScreenIsDrawn() throws {
        try Self.openOne()
        Drawn.startOver()
        let open = try Opened(\.hourInParagraphs)
        defer { open.close() }
        open.waitForTimes()
        Stage.run(0.5)
        // Four paragraphs fill the screen. They are drawn once more when a word
        // can be tapped.
        XCTAssertLessThanOrEqual(Drawn.counts["line", default: 0], 20, "opened")
        XCTAssertGreaterThan(Drawn.counts["line", default: 0], 3)
        Drawn.startOver()
        // Half an hour on: the page goes there past fifty others.
        try open.play(from: 1_800)
        Stage.run(1)
        XCTAssertLessThanOrEqual(Drawn.counts["line", default: 0], 30, "played")
        let scroll = try XCTUnwrap(open.page.find(UIScrollView.self))
        XCTAssertEqual((scroll.contentOffset.y + scroll.bounds.height / 2) / scroll.contentSize.height, 0.5, accuracy: 0.02)
    }

    /// The words are there however narrow the page is.
    func testAVeryNarrowPageHasItsWords() throws {
        let words = Array(repeating: "word", count: 500), stage = Stage()
        defer { stage.close() }
        Drawn.startOver()
        stage.show(ScrollView {
            Paragraph(
                line: Reading.Line(id: 0, first: 0, words: words), width: 120, player: AudioPlayer(), hasSound: false
            )
            .frame(width: 120)
        })
        Stage.run(0.5)
        XCTAssertGreaterThan(Drawn.counts["line"] ?? 0, 0)
        XCTAssertGreaterThan(try XCTUnwrap(stage.find(UIScrollView.self)).contentSize.height, 2_000)
    }

    func testTheWordsLightWhenTheyAreSpoken() throws {
        let open = try Opened(\.hourInParagraphs)
        defer { open.close() }
        let take = try XCTUnwrap(open.rig.store.take(open.id))
        let simple = try XCTUnwrap(WordTimeline(shown: Reading.words(take.text), heard: open.rig.store.times(for: open.id)))
        XCTAssertNil(open.player.spoken, "every word is in ink before it is played")
        for place in [0, 0.4, 600.1, 1_799.9, 3_590] {
            let start = Date.now
            try open.play(from: place)
            Stage.run(0.3)
            open.player.pause()
            let position = try XCTUnwrap(open.player.position)
            XCTAssertEqual(position, place, accuracy: Date.now.timeIntervalSince(start) + 0.1)
            XCTAssertEqual(open.player.spoken, simple.spoken(by: position))
        }
        open.player.stop()
        XCTAssertNil(open.player.spoken)
    }

    // MARK: The times of the words

    func testTheTimesComeLaterAndAreTheSame() throws {
        let open = try Opened(\.hour, waits: false)
        defer { open.close() }
        XCTAssertNil(open.player.timeline, "the first picture does not wait for nine thousand times")
        // Playing begins before they are there.
        try open.play(from: 600)
        open.waitForTimes()
        let take = try XCTUnwrap(open.rig.store.take(open.id))
        XCTAssertEqual(open.player.timeline, WordTimeline(
            shown: Reading.words(take.text), heard: open.rig.store.times(for: open.id)
        ))
        // It played on while the times were matched, on a busy machine for many
        // seconds. Two and a half words are spoken in each.
        open.player.pause()
        let played = try XCTUnwrap(open.player.position) - 600
        XCTAssertGreaterThan(played, 0)
        XCTAssertEqual(Double(try XCTUnwrap(open.player.spoken)), 1_501 + played * 2.5, accuracy: 10)
    }

    /// The words are written again while the times of the old ones are still
    /// being matched, and once more when they are there.
    func testNewWordsNeverGetTheTimesOfOldOnes() throws {
        let open = try Opened(\.hour, waits: false)
        defer { open.close() }
        for (round, count) in [7_000, 40].enumerated() {
            var take = try XCTUnwrap(open.rig.store.take(open.id))
            take.text = (0..<count).map { "new\(round)x\($0)" }.joined(separator: " ")
            let heard = (0..<count).map { TimedWord(text: "new\(round)x\($0)", start: Double($0), end: Double($0) + 0.5) }
            let expected = WordTimeline(shown: Reading.words(take.text), heard: heard)
            open.rig.store.update(take)
            open.rig.store.setTimes(heard, for: open.id)
            Stage.run(until: { open.player.timeline == expected })
            // Long enough for a search for the old words to end too.
            Stage.run(0.5)
            XCTAssertEqual(open.player.timeline, expected)
        }
    }

    // MARK: Work on the whole text

    /// A corrected word takes the times away for a moment. The page stays where
    /// the person has it, and a new start goes to the voice again.
    func testACorrectedWordDoesNotMoveThePage() throws {
        let open = try Opened(\.hourInParagraphs)
        defer { open.close() }
        try open.play(from: 600)
        open.player.pause()
        Stage.run(0.5)
        let scroll = try XCTUnwrap(open.page.find(UIScrollView.self))
        scroll.contentOffset.y += 150
        Stage.run(0.3)
        let place = scroll.contentOffset.y, times = open.player.timeline
        XCTAssertGreaterThan(place, 1_000, "the page is at the voice")

        var take = try XCTUnwrap(open.rig.store.take(open.id))
        take.text += " again"
        open.rig.store.update(take)
        Stage.run(until: { open.player.timeline != nil && open.player.timeline != times })
        XCTAssertNotNil(open.player.spoken)
        Stage.run(1)
        XCTAssertEqual(scroll.contentOffset.y, place, accuracy: 1)

        open.player.stop()
        Stage.run(0.1)
        try open.play(from: 600)
        Stage.run(1)
        XCTAssertNotEqual(scroll.contentOffset.y, place, accuracy: 50)
    }

    func testAPressDoesNotCountTheWords() throws {
        let open = try Opened(\.hour)
        defer { open.close() }
        try open.play(from: 0)
        Drawn.startOver()
        open.player.pause()
        open.page.draw()
        Stage.run(0.2)
        XCTAssertGreaterThan(Drawn.counts["take", default: 0], 0, "the button changes")
        XCTAssertNil(Drawn.counts["facts"], "and the nine thousand words are not counted for it")
    }

    func testATappedWordAndHowOftenItIsSaid() {
        let text = """
        «Привет», the 7:30 train… Привет привет, ПРИВЕТ-привет! don’t Don’t (don’t) İstanbul istanbul ΟΔΟΣ οδός Οδοσ\r\n\
        שלום, "שלום" — — ... 12 12. №12 ß SS straße STRASSE\u{2028}e\u{301}cole École école ﬁn fin 👍 👍🏽 a\u{A0}b


          i I ı 3.5% 3.5
        """
        let lines = Reading.lines(text)
        let tokens = WordFix.tokens(in: text)
        for token in tokens {
            XCTAssertEqual(Reading.word(token.index, in: lines), token.text)
            let core = WordFix.stripPunctuation(token.text).core
            for spoken in [token.text, core, core.uppercased(), " \(core) "] {
                XCTAssertEqual(Reading.count(of: spoken, in: lines), WordFix.occurrenceCount(of: spoken, in: text), spoken)
            }
        }
        XCTAssertNil(Reading.word(tokens.count, in: lines))
        XCTAssertNil(Reading.word(-1, in: lines))
        XCTAssertNil(Reading.word(0, in: Reading.lines(" \n ")))
    }

    func testTheNameOfASharedFileIsTheSame() {
        let long = (0..<9_000).map { "слово\($0)" }.joined(separator: " ")
        for text in [
            long, "\n\n  \r\n" + long, String(repeating: "\n", count: 1_200) + "First words after much air " + long,
            String(repeating: "x", count: 3_000) + " " + long, "one two three\n" + long, "one two three four five six seven" + String(repeating: " ", count: 2_000) + "eight",
            String(repeating: "/ ", count: 700) + long, "...a:b*c?d \u{7}" + long, "", "   ", "שלום לכולם " + long,
            (0..<6).map { _ in String(repeating: "w", count: 140) }.joined(separator: " ") + " " + String(repeating: "v", count: 400),
        ] {
            XCTAssertEqual(TakeShare.fileBaseName(text: text, recordedAt: .distantPast), Self.simpleFileName(text) ?? TakeShare.fileBaseName(text: "", recordedAt: .distantPast))
        }
    }

    /// The name as it was made before, from the whole text.
    private static func simpleFileName(_ text: String) -> String? {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t").union(.controlCharacters)
        let marks = CharacterSet(charactersIn: ".,;:!?-–—…'\"()[]")
        guard let line = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) else { return nil }
        let cleaned = String(line.unicodeScalars.map { forbidden.contains($0) ? Character(" ") : Character($0) })
        var chosen: [String] = []
        var length = 0
        for word in cleaned.split(whereSeparator: \.isWhitespace).map(String.init).prefix(7) {
            let extra = chosen.isEmpty ? word.count : word.count + 1
            if !chosen.isEmpty && length + extra > 48 { break }
            chosen.append(word)
            length += extra
        }
        var stem = String(chosen.joined(separator: " ").prefix(48))
            .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: marks)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.hasPrefix(".") { stem.removeFirst() }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        let solid = stem.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }
        return solid.count >= 2 ? stem : nil
    }

    // MARK: The look

    /// Every paragraph beside the one `Text` it was, half of it spoken.
    func testAParagraphLooksAsBefore() throws {
        let library = try Library(count: 1, withTheHour: true)
        defer { library.clean() }
        for (language, words) in Self.texts {
            let line = Reading.Line(id: 0, first: 20, words: words)
            for (width, scale) in [(353, 3), (300, 2)] as [(CGFloat, CGFloat)] {
                for size in [DynamicTypeSize.large, .accessibility1] {
                    for inked in [nil, words.count / 2] {
                        let player = AudioPlayer()
                        if let inked { try pause(player, after: line.first + inked, in: library) }
                        // The page runs as its first paragraph does, and this may be another.
                        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                            let old = OldLine(line: line, inked: inked ?? words.count, tappable: inked != nil)
                            let new = Paragraph(line: line, width: width, player: player, hasSound: true)
                            let pictures = try [AnyView(old), AnyView(new)].map { view in
                                try picture(of: view
                                    .typeset(Bauspiel.Typography.wordsSmall)
                                    .frame(width: width, alignment: .leading)
                                    .environment(\.layoutDirection, direction)
                                    .environment(\.dynamicTypeSize, size), scale: scale)
                            }
                            XCTAssertNil(
                                Self.difference(pictures[0], pictures[1]), "\(language) \(width) \(size) \(direction) \(inked ?? -1)"
                            )
                        }
                        player.stop()
                    }
                }
            }
        }
    }

    /// A player that has come so many words far and rests there.
    private func pause(_ player: AudioPlayer, after count: Int, in library: Library) throws {
        player.play(library.root.appending(path: "audio/\(library.hour.uuidString).wav"), from: 60)
        player.pause()
        XCTAssertEqual(try XCTUnwrap(player.position), 60, accuracy: 1)
        reach(count, player)
    }

    private func reach(_ count: Int, _ player: AudioPlayer) {
        let heard = (0..<10_000).map { TimedWord(text: "w", start: $0 < count ? 0 : 3_000, end: 3_000) }
        player.timeline = WordTimeline(shown: heard.map(\.text), heard: heard)
        XCTAssertEqual(player.spoken, count)
    }

    static let texts: [(String, [String])] = [
        ("English", made("the a we it is about river forest morning because however together somewhere meeting", 450)),
        ("Russian", made("тишина утро дорога окно письмо вопрос и в не что потому сегодня разговаривать", 450)),
        ("Hebrew", made("שלום בית אני היום מים ספר לקרוא ערב בוקר תשובה את של על", 450)),
        ("Greek", made("καλημέρα το σπίτι και η θάλασσα γράμμα είναι απάντηση με", 450)),
        ("mixed", made("the Год тишина river 7:30 письмо $400 об open к and окно", 450)),
        ("short", made("the a we it is about river forest", 90)),
        // A line ends after a hyphen, and so may a piece.
        ("hyphens", made("well-known state-of-the-art the a twenty-five we it-is", 450)),
    ]

    /// The same words in every run, with a full stop now and then.
    static func made(_ vocabulary: String, _ count: Int) -> [String] {
        var luck = Library.Luck(seed: UInt64(count))
        let words = vocabulary.split(separator: " ").map(String.init)
        return (0..<count).map { index in
            words[Int(luck.next() % UInt64(words.count))] + (index % 11 == 10 ? "." : "")
        }
    }

    /// What anybody could see. Two of 255 is what the system rounds otherwise
    /// when the same letters lie in two layers and not in one, and it adds a
    /// row of pixels to a text or not by the last digit of its height.
    static func difference(_ one: CGImage, _ other: CGImage) -> String? {
        guard one.width == other.width, abs(one.height - other.height) <= 1 else {
            return "\(one.width)x\(one.height) and \(other.width)x\(other.height)"
        }
        let pixels = [one, other].map { image -> [UInt8] in
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { room in
                CGContext(
                    data: room.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
        guard pixels.allSatisfy({ $0.contains { $0 != 0 } }) else { return "nothing was drawn" }
        let row = one.width * 4
        var found: String?
        for (above, below) in [(0, 0), (1, 0), (0, 1)] {
            var wrong = 0, most = 0, first = 0
            for line in 0..<min(one.height - above, other.height - below) {
                let old = pixels[0][(line + above) * row..<(line + above + 1) * row]
                let new = pixels[1][(line + below) * row..<(line + below + 1) * row]
                let same = old.withUnsafeBytes { old in new.withUnsafeBytes { memcmp(old.baseAddress!, $0.baseAddress!, row) == 0 } }
                guard !same else { continue }
                for (old, new) in zip(old, new) where abs(Int(old) - Int(new)) > 2 {
                    if wrong == 0 { first = line }
                    wrong += 1
                    most = max(most, abs(Int(old) - Int(new)))
                }
            }
            guard wrong > 0 else { return nil }
            found = found ?? "\(wrong) values differ, by \(most) at most, from row \(first) of \(one.height)"
        }
        return found
    }

    /// The height of every paragraph is known before it is drawn, in every
    /// writing, and so is the place of everything under it.
    func testAParagraphIsAsHighAsItWasMeasured() throws {
        let short = Self.texts.map { ($0.0, Array($0.1.prefix(90))) } + [
            ("Chinese", Self.made("今天我们去河边散步然后回家 早上好 会议 the plan 今天天气很好所以我们决定出去走走", 90)),
            ("Arabic", Self.made("مرحبا بيت أنا اليوم ماء كتاب صباح the plan", 90)),
            ("Thai", Self.made("สวัสดี ตอนเช้า บ้าน แม่น้ำ the ประชุม", 90)),
            ("pictures", Self.made("the river 👍 forest 👩‍👩‍👧 morning because 🎉 letter", 90)),
        ]
        for (language, words) in short + Self.texts {
            for (width, scale) in [(353, 3), (300, 2)] as [(CGFloat, CGFloat)] {
                for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                    for count in [1, 9, 40, words.count] {
                        let line = Reading.Line(id: 0, first: 0, words: Array(words.prefix(count)))
                        for size in [17, 40] as [CGFloat] {
                            let font = OnestCascade.ctFont("Onest-Regular", size: size)
                            let style = PageSetting.Style(
                                font: font, lineSpacing: 4.75, width: width, direction: direction, scale: scale
                            )
                            let page = PageSetting()
                            page.set([line], style, air: 20, screen: 100_000)
                            let measured = page.paragraphs.flatMap(\.strips).reduce(0) { $0 + ($1.height ?? 0) }
                            let renderer = ImageRenderer(content: OldLine(line: line, inked: 5, tappable: true)
                                .font(Font(font)).lineSpacing(4.75)
                                .frame(width: width, alignment: .leading)
                                .environment(\.layoutDirection, direction))
                            renderer.scale = scale
                            var drawn: CGFloat = 0
                            renderer.render { height, _ in drawn = height.height }
                            // Over hundreds of lines the last digit of the sum may take one more pixel.
                            let accuracy = count > 100 ? 1 / scale + 0.01 : 0.01
                            XCTAssertEqual(measured, drawn, accuracy: accuracy, "\(language), \(count) words, \(width) \(size) \(direction)")
                        }
                    }
                }
            }
        }
    }

    /// Wherever a finger takes the page, the words are there and where they
    /// were when all of it was drawn, also in another text size.
    func testTheWordsAreWhereverThePageIs() throws {
        let texts = [Self.texts[5].1, Array(Self.texts[1].1.prefix(120)), Array(Self.texts[6].1.prefix(60))]
        let lines = Reading.lines((0..<24).map { texts[$0 % 3].joined(separator: " ") }.joined(separator: "\n\n"))
        for size in [DynamicTypeSize.large, .accessibility1] {
            let old = Stage(), new = Stage()
            old.show(OldReader(lines: lines, voice: Voice(), opensAt: nil).scrollIndicators(.hidden).environment(\.dynamicTypeSize, size))
            new.show(
                Reader(
                    lines: lines, role: Bauspiel.Typography.wordsSmall, player: AudioPlayer(), hasSound: false, opensAt: nil,
                    footer: { Text("The end") }, hear: { _ in }
                )
                .scrollIndicators(.hidden).environment(\.dynamicTypeSize, size)
            )
            let pages = [old, new]
            pages.forEach { $0.bringForward(); $0.settle() }
            let scrolls = try pages.map { try XCTUnwrap($0.find(UIScrollView.self)) }
            XCTAssertEqual(scrolls[0].contentSize.height, scrolls[1].contentSize.height, accuracy: 0.4)
            let end = scrolls[0].contentSize.height - scrolls[0].bounds.height
            for share in [0.1, 0.45, 0.5, 0.9, 1, 0.3, 0] {
                let pictures = try zip(pages, scrolls).map { page, scroll in
                    page.bringForward()
                    scroll.contentOffset.y = (end * share).rounded()
                    page.draw()
                    return try XCTUnwrap(page.picture())
                }
                XCTAssertNil(Self.difference(pictures[0], pictures[1]), "\(size), at \(share)")
            }
            pages.forEach { $0.close() }
        }
    }

    /// A word that is corrected draws its own paragraph, and the others stay
    /// what they are.
    func testACorrectedWordMeasuresItsParagraphOnly() throws {
        let style = PageSetting.Style(
            font: OnestCascade.ctFont("Onest-Regular", size: 17), lineSpacing: 4.75, width: 353, direction: .leftToRight, scale: 3
        )
        func text(_ middle: String) -> [Reading.Line] {
            Reading.lines((0..<9).map { $0 == 4 ? middle : Self.texts[5].1.joined(separator: " ") + " \($0)" }.joined(separator: "\n\n"))
        }
        let page = PageSetting()
        page.set(text("one two"), style, air: 20, screen: 800)
        Stage.run(until: { page.isWhole })
        let before = page.paragraphs, lines = text("one two three")
        page.set(lines, style, air: 20, screen: 800)
        XCTAssertTrue(page.isWhole, "a page that is read never loses its end")
        XCTAssertEqual(page.paragraphs.map(\.line), lines)
        for (old, new) in zip(before, page.paragraphs) where !old.strips.isEmpty {
            let isTheSame = old.line == new.line
            XCTAssertEqual(old.strips[0] === new.strips[0], isTheSame, "paragraph \(new.id)")
            XCTAssertEqual(new.strips.flatMap(\.piece.words.words), new.line.words)
            XCTAssertEqual(new.strips.first?.piece.words.first, new.line.first)
        }

        // One that comes out otherwise than it was measured has the say.
        let id = page.paragraphs[2].id
        page.correct(id, to: 500)
        XCTAssertEqual(page.paragraphs[2].strips.map(\.height), [500])
        XCTAssertTrue(page.isWhole)
        XCTAssertTrue(page.paragraphs[0].strips[0] === before[0].strips[0])
    }

    /// The whole reader beside the one it was: opened, opened at a word a
    /// search found, and following the voice.
    func testTheReaderShowsTheSamePlace() throws {
        let library = try Library(count: 1, withTheHour: true)
        defer { library.clean() }
        let english = Self.made("we listen and write it down before the meeting", 1_300), short = Self.texts[5].1
        let hebrew = Self.texts[2].1 + Self.texts[2].1
        for (name, paragraphs) in [("English", [english, short, english, short]), ("Hebrew", [hebrew, hebrew])] {
            let lines = Reading.lines(paragraphs.map { $0.joined(separator: " ") }.joined(separator: "\n\n"))
            let count = paragraphs.reduce(0) { $0 + $1.count }
            for opensAt in [nil, name == "Hebrew" ? count / 2 : count - 3] {
                let player = AudioPlayer(), voice = Voice()
                let old = Stage(), new = Stage()
                func compare(_ what: String) throws {
                    var pictures: [CGImage] = [], places: [String] = []
                    for page in [old, new] {
                        page.bringForward()
                        page.settle()
                        pictures.append(try XCTUnwrap(page.picture()))
                        if let scroll = page.find(UIScrollView.self) { places.append("\(scroll.contentOffset.y) of \(scroll.contentSize.height)") }
                    }
                    XCTAssertNil(Self.difference(pictures[0], pictures[1]), "\(name), \(what), opened at \(opensAt ?? 0): \(places)")
                }
                old.show(OldReader(lines: lines, voice: voice, opensAt: opensAt).scrollIndicators(.hidden))
                new.show(
                    Reader(
                        lines: lines, role: Bauspiel.Typography.wordsSmall, player: player, hasSound: true, opensAt: opensAt,
                        footer: { Text("The end") }, hear: { _ in }
                    )
                    .scrollIndicators(.hidden)
                )
                try compare("opened")
                // The voice is far away, and the page goes to it.
                for word in [count / 3, count - 40] {
                    voice.spoken = word
                    if player.position == nil { try pause(player, after: word, in: library) } else { reach(word, player) }
                    try compare("the voice at \(word)")
                }
                player.stop()
                old.close()
                new.close()
            }
        }
    }

    /// A word that a search found is in view, however long the lines before it
    /// are: the page stands where one would whose every line was laid out.
    func testAFoundWordIsWhereThePageOpens() throws {
        let english = Self.made("we listen and write it down before the meeting", 1_300), short = Self.texts[5].1
        let lines = Reading.lines([english, short, english, short].map { $0.joined(separator: " ") }.joined(separator: "\n\n"))
        for word in [2_777, 2_740, 2_600, 2_000, 1_350, 700] {
            let whole = Stage()
            whole.show(OldReader(lines: lines, voice: Voice(), opensAt: word).scrollIndicators(.hidden))
            whole.settle()
            let there = try XCTUnwrap(whole.picture())
            whole.close()
            for run in 1...3 {
                let page = Stage()
                page.show(
                    Reader(
                        lines: lines, role: Bauspiel.Typography.wordsSmall, player: AudioPlayer(), hasSound: true, opensAt: word,
                        footer: { Text("The end") }, hear: { _ in }
                    )
                    .scrollIndicators(.hidden)
                )
                page.settle()
                let scroll = try XCTUnwrap(page.find(UIScrollView.self))
                XCTAssertNil(
                    Self.difference(there, try XCTUnwrap(page.picture())),
                    "word \(word), run \(run): \(scroll.contentOffset.y) of \(scroll.contentSize.height)"
                )
                page.close()
            }
        }
    }

    /// The same on the whole page of an hour, which is still quick to open.
    func testAFoundWordOpensAnHourAtItsPlace() throws {
        try Self.openOne()
        for (what, which) in [("one paragraph", \Library.hour), ("paragraphs", \.hourInParagraphs)] as [(String, KeyPath<Library, UUID>)] {
            for share in [0, 0.3, 0.6, 0.9] {
                let open = try Opened(which, foundAt: share)
                defer { open.close() }
                open.page.settle()
                let scroll = try XCTUnwrap(open.page.find(UIScrollView.self))
                // The page puts the word as far down the screen as it is into its paragraph. In
                // the hour of 100 paragraphs each of these words is the first of one, so it
                // stands at the top. On an iPad that is 4 % of the page away from the other.
                let down = which == \Library.hour ? share : 0
                let middle = (scroll.contentOffset.y + down * scroll.bounds.height) / scroll.contentSize.height
                XCTAssertEqual(middle, share, accuracy: 0.02, "\(what), a word at \(share)")
                holds(open.firstPicture, within: 0.25, "\(what), a word at \(share), the first picture")
                let before = scroll.contentOffset.y
                Stage.run(1)
                XCTAssertEqual(scroll.contentOffset.y, before, "it stays there")
                guard share == 0.3 else { continue }
                try open.play(from: 600)
                Drawn.startOver()
                let start = Stage.cpu()
                Stage.run(2)
                holds(Stage.cpu() - start, within: 0.2, "\(what), two seconds of playing")
                XCTAssertLessThanOrEqual(Drawn.counts["line", default: 0], 10, what)
            }
        }
    }

    func testAWrongWidthLeavesTheParagraphWhole() throws {
        let words = Self.texts[0].1, line = Reading.Line(id: 0, first: 0, words: words)
        for width in [340, 353, 370, 700] as [CGFloat] {
            let page = Stage(), old = Stage()
            old.show(ScrollView { OldLine(line: line, inked: words.count, tappable: false).frame(width: 353).typeset(Bauspiel.Typography.wordsSmall) }.scrollIndicators(.hidden))
            Stage.run(0.3)
            let before = try XCTUnwrap(old.picture())
            page.show(ScrollView {
                Paragraph(line: line, width: width, player: AudioPlayer(), hasSound: false).frame(width: 353).typeset(Bauspiel.Typography.wordsSmall)
            }.scrollIndicators(.hidden))
            Stage.run(0.3)
            XCTAssertNil(Self.difference(before, try XCTUnwrap(page.picture())), "worked out for \(width)")
            old.close()
            page.close()
        }
    }

    func testThePiecesHoldEveryWordOnce() {
        for (language, words) in Self.texts {
            for width in [100, 250, 353, 900] as [CGFloat] {
                for size in [14, 17, 28, 53] as [CGFloat] {
                    let line = Reading.Line(id: 3, first: 1_000, words: words)
                    let set = CTFontCreateWithName("Onest-Regular" as CFString, size, nil)
                    let pieces = Piece.cut(line, font: set, lineSpacing: 4.75, width: width, direction: .leftToRight)
                    let what = "\(language) \(width) \(size)"
                    let text = pieces.map { $0.words.words.joined(separator: " ") + $0.after }.joined()
                    XCTAssertEqual(text, words.joined(separator: " "), what)
                    var next = 1_000
                    for piece in pieces {
                        XCTAssertEqual(piece.words.first, next, what)
                        // The next one may begin inside the same word.
                        next += piece.words.words.count - (piece.after.isEmpty ? 1 : 0)
                    }
                    let heights = Set(pieces.dropLast().map { $0.height + 4.75 })
                    XCTAssertLessThanOrEqual(heights.count, 1, "\(what): equally high")
                    heights.forEach { XCTAssertEqual($0, $0.rounded(), accuracy: 0.01, what) }
                    XCTAssertEqual(Set(pieces.map(\.id)).count, pieces.count)
                }
            }
        }
    }
}

// MARK: - A page and what it was before

/// A made-up hour on its own page, as in the app.
@MainActor
private struct Opened {
    let library: Library
    let rig: SpeedRig
    let page = Stage()
    let player = AudioPlayer()
    let id: UUID
    /// Seconds of the main thread.
    let firstPicture: TimeInterval

    /// `foundAt`: a search found a word so far into the take, from 0 to 1.
    init(
        _ which: KeyPath<Library, UUID>, waits: Bool = true, foundAt: Double? = nil,
        before: (SpeedRig, UUID) -> Void = { _, _ in }
    ) throws {
        library = try Library(count: 2, withTheHour: true)
        rig = SpeedRig(store: TakeStore(root: library.root))
        let id = library[keyPath: which], player = player
        self.id = id
        before(rig, id)
        let words = rig.store.take(id)?.text.split(whereSeparator: \.isWhitespace).count ?? 0
        let word = foundAt.map { Int(Double(words) * $0) }
        let start = Stage.cpu()
        page.show(rig.dress(NavigationStack { TakeView(id: id, foundWord: word, player: player) }))
        firstPicture = Stage.cpu() - start
        if waits { Stage.run(1) }
    }

    func waitForTimes() { Stage.run(until: { player.timeline != nil }) }

    func play(from start: TimeInterval) throws {
        player.play(try XCTUnwrap(rig.store.take(id).flatMap(rig.store.audioURL)), from: start)
        Stage.run(until: { player.position != nil }, 5)
        Stage.run(0.5)
    }

    func close() {
        player.stop()
        page.close()
        library.clean()
    }
}

extension Stage {
    func bringForward() { find(UIScrollView.self)?.window?.makeKeyAndVisible() }

    /// What the window shows.
    func picture() -> CGImage? {
        guard let window = find(UIScrollView.self)?.window else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.cgImage
    }
}

@MainActor
@Observable
private final class Voice {
    var spoken: Int?
}

/// The reader as simply as it can be drawn, with every line laid out, so that
/// nothing is guessed.
private struct OldReader: View {
    let lines: [Reading.Line]
    let voice: Voice
    let opensAt: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        if line.words.isEmpty {
                            Color.clear.frame(height: Bauspiel.Typography.wordsSmall.lineHeight * 0.75)
                        } else {
                            OldLine(line: line, inked: inked(line), tappable: voice.spoken != nil).equatable().id(line.id)
                        }
                    }
                    Text("The end").padding(.top, 16)
                }
                .typeset(Bauspiel.Typography.wordsSmall)
                .inItsOwnDirection(lines.first { !$0.words.isEmpty }?.words.joined(separator: " ") ?? "")
                .padding(.horizontal, TakeView.margin)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .task(id: lines.isEmpty) {
                guard let opensAt, opensAt > 0,
                      let line = lines.last(where: { !$0.words.isEmpty && $0.first <= opensAt }) else { return }
                let share = Double(opensAt - line.first) / Double(line.words.count)
                proxy.scrollTo(line.id, anchor: UnitPoint(x: 0, y: min(1, share)))
            }
            .onChange(of: holding) { _, current in
                guard let current else { return }
                withAnimation(Bauspiel.Motion.move) { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func inked(_ line: Reading.Line) -> Int {
        guard let spoken = voice.spoken else { return line.words.count }
        return min(max(spoken - line.first, 0), line.words.count)
    }

    private var holding: Int? {
        guard let spoken = voice.spoken, spoken > 0 else { return nil }
        return lines.last { !$0.words.isEmpty && $0.first < spoken }?.id
    }
}

/// A paragraph as it was drawn before: one `Text`, a run and a link a word.
private struct OldLine: View, Equatable {
    let line: Reading.Line
    let inked: Int
    let tappable: Bool

    var body: some View {
        Text(attributed)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.words.joined(separator: " "))
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for (offset, word) in line.words.enumerated() {
            var run = AttributedString(offset + 1 < line.words.count ? word + " " : word)
            run.foregroundColor = offset < inked ? Bauspiel.Palette.ink : Bauspiel.Palette.grey
            if tappable { run.link = URL(string: "openramble-word:\(line.first + offset)") }
            result.append(run)
        }
        return result
    }
}
