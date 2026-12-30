@testable import DictationCore
import Foundation
import XCTest

/// A question of an AI app and its answer, on their way between the command and the app.
final class SpokenQuestionTests: XCTestCase {
    private var support = URL(fileURLWithPath: "/")
    private var post: QuestionPost { QuestionPost(support: support) }
    private let me = ProcessInfo.processInfo.processIdentifier

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appending(path: "questions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: support) }

    private var files: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: support.appending(path: "Questions").path)) ?? []
    }

    private func question(_ text: String = "Green or blue?", from: String? = "Claude Code", asker: Int32? = nil) throws -> SpokenQuestion {
        try XCTUnwrap(SpokenQuestion(text, from: from, asker: asker ?? me))
    }

    func testTheQuestionGoesOverAndTheAnswerComesBack() async throws {
        let question = try question(), post = post
        var app: Task<Void, any Error>?
        let ending = try await post.ask(question, for: .seconds(60), tell: {
            // Only this user account can read it.
            let file = support.appending(path: "Questions/\(files[0])").path
            XCTAssertEqual(try? FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
            XCTAssertEqual(post.takeQuestion(question.id), question)
            XCTAssertNil(post.takeQuestion(question.id), "nobody gets it twice")
            app = Task { try await post.give(.words("Blue."), to: question, within: .seconds(60)) }
        })
        XCTAssertEqual(ending, .reply(.words("Blue.")))
        try await app?.value
        XCTAssertEqual(files, [])
    }

    /// Nobody waits any more. The app has to know, because the words would be nowhere.
    func testAnAnswerThatNobodyTakesComesBack() async throws {
        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/bin/sh")
        gone.arguments = ["-c", "exit 0"]
        try gone.run()
        gone.waitUntilExit()
        for (asker, limit) in [(gone.processIdentifier, Duration.seconds(60)), (me, .zero)] {
            do {
                try await post.give(.words("Blue."), to: question(asker: asker), within: limit)
                XCTFail("taken by nobody")
            } catch { XCTAssertEqual(error as? QuestionPost.NotTaken, QuestionPost.NotTaken()) }
            XCTAssertEqual(files, [], "no word stays on the disk")
        }
    }

    func testWhoeverAsksHearsHowItEnded() async throws {
        let post = post
        func ask(for patience: Duration, pickup: Duration = .seconds(60), isTaken: Bool, isWanted: Bool = true) async throws -> QuestionPost.Ending {
            let question = try question()
            return try await post.ask(
                question, for: patience, pickup: pickup, tell: { if isTaken { _ = post.takeQuestion(question.id) } },
                isWanted: { isWanted }
            )
        }
        let notTaken = try await ask(for: .seconds(60), pickup: .zero, isTaken: false)
        XCTAssertEqual(notTaken, .notTaken)
        let late = try await ask(for: .zero, isTaken: true)
        XCTAssertEqual(late, .nobodyAnswered)
        let givenUp = try await ask(for: .seconds(60), isTaken: true, isWanted: false)
        XCTAssertEqual(givenUp, .givenUp)
        XCTAssertEqual(files, [])
    }

    /// Any program can ask, so what it says is cut to what the window has room for, also where the app reads it.
    func testAQuestionIsOneShortLineThatSaysWhatItShows() throws {
        XCTAssertNil(SpokenQuestion(" \n\u{202E}", from: nil, asker: me))
        let turned = try question("Green\n\tor \u{202E}blue\u{0007}?", from: " ")
        XCTAssertEqual(turned.text, "Green or blue ?")
        XCTAssertNil(turned.from)
        XCTAssertEqual(try question("می\u{200C}خواهم 👩‍💻?").text, "می\u{200C}خواهم 👩‍💻?")

        let long = String(repeating: "a", count: 9_000)
        let json = #"{"id":"\#(UUID().uuidString)","text":"\#(long)","from":"\#(long)","asker":\#(me)}"#
        let read = try JSONDecoder().decode(SpokenQuestion.self, from: Data(json.utf8))
        XCTAssertEqual(read.text.count, SpokenQuestion.longestText)
        XCTAssertEqual(read.from?.count, SpokenQuestion.longestName)
    }
}
