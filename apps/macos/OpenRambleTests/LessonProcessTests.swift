import VoiceLessons
import XCTest

/// The helper as a process: its job goes in, its lines come out, and it stands
/// still or ends when it is told to. A shell plays the helper.
@MainActor
final class LessonProcessTests: XCTestCase {
    private let job = LessonJob(
        takes: (0..<2000).map {
            LessonTake(id: "\($0)", path: "/History/\(UUID().uuidString).wav", date: Date(timeIntervalSince1970: 0), seconds: 4)
        },
        model: "/m", modelSum: "a", current: nil, teacher: "/t", company: "", voices: "/v", voice: nil, personal: "/p"
    )

    func testTheJobGoesInAndTheLinesComeOut() async throws {
        let size = try JSONEncoder().encode(job).count
        XCTAssertGreaterThan(size, 1 << 16, "more than a pipe holds at once")
        // It answers only if every byte of the job arrived.
        let helper = try start("""
            [ $(wc -c) -eq \(size) ] || exit 3
            printf '{"working":{"_0":"voices","share":0.5}}\\n{"done":'
            printf '{"_0":{"tooLittle":{"minutes":3,"needed":20}}}}\\n'
            """)
        let news = await everything(from: helper)
        XCTAssertEqual(news, [
            .said(.working(.voices, share: 0.5)), .said(.done(.tooLittle(minutes: 3, needed: 20))), .gone(status: 0),
        ])
    }

    /// Writing to a program that is gone sends a signal that ends the writer.
    func testAHelperThatNeverReadsItsJobDoesNotEndRamble() async throws {
        let news = await everything(from: try start("exec 0<&-; exit 7"))
        XCTAssertEqual(news, [.gone(status: 7)])
    }

    func testAMissingHelperIsAnError() {
        XCTAssertThrowsError(try LessonProcess(program: URL(filePath: "/nowhere/ramble-lessons"), job: job))
    }

    func testItStandsStillAndGoesOn() async throws {
        let helper = try start("""
            cat > /dev/null
            while :; do printf '{"working":{"_0":"lesson","share":0.5}}\\n'; sleep 0.01; done
            """)
        let count = Counter()
        let listener = Task { for await _ in helper.news { count.value += 1 } }
        for _ in 0..<6_000 where count.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        helper.pause()
        // What it said before is read first. Then nothing comes.
        try await Task.sleep(for: .milliseconds(200))
        let still = count.value
        XCTAssertGreaterThan(still, 0)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(count.value, still)

        helper.goOn()
        for _ in 0..<6_000 where count.value == still { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(count.value, still)
        helper.end()
        await listener.value
    }

    func testItEndsAlsoWhileItStandsStill() async throws {
        let helper = try start("cat > /dev/null; while :; do sleep 0.01; done")
        helper.pause()
        helper.end()
        let news = await everything(from: helper)
        XCTAssertEqual(news.count, 1)
        XCTAssertNotEqual(news, [.gone(status: 0)])
    }

    // MARK: Helpers

    private final class Counter { var value = 0 }

    private func start(_ script: String) throws -> LessonProcess {
        try LessonProcess(program: URL(filePath: "/bin/sh"), arguments: ["-c", script], job: job)
    }

    private func everything(from helper: LessonProcess) async -> [LessonNews] {
        var all: [LessonNews] = []
        for await news in helper.news { all.append(news) }
        return all
    }
}
