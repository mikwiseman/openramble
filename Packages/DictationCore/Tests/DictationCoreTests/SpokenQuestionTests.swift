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

    /// An answer that is ready changes nothing where nobody waits for it any more.
    func testWhoeverAsksHearsHowItEnded() async throws {
        let post = post, ready = try JSONEncoder().encode(QuestionPost.Reply.words("Blue."))
        func ask(for patience: Duration, pickup: Duration = .seconds(60), isTaken: Bool, isWanted: Bool = true) async throws -> QuestionPost.Ending {
            let question = try question(), reply = support.appending(path: "Questions/\(question.id.uuidString).reply.json")
            return try await post.ask(question, for: patience, pickup: pickup, tell: {
                guard isTaken else { return }
                XCTAssertEqual(post.takeQuestion(question.id), question)
                XCTAssertNotNil(try? LocalFile.writeOutOfBackup(ready, to: reply))
            }, isWanted: { isWanted })
        }
        let notTaken = try await ask(for: .seconds(60), pickup: .zero, isTaken: false)
        XCTAssertEqual(notTaken, .notTaken)
        let late = try await ask(for: .zero, isTaken: true)
        XCTAssertEqual(late, .nobodyAnswered)
        let givenUp = try await ask(for: .seconds(60), isTaken: true, isWanted: false)
        XCTAssertEqual(givenUp, .givenUp)
        XCTAssertEqual(files, [])
    }

    /// The command ended with the answer in hand, or cleared up behind itself. That is no receipt.
    func testAnAnswerThatOnlyDisappearedHasNotArrived() async throws {
        for isInHand in [true, false] {
            let question = try question(), post = post
            let reply = support.appending(path: "Questions/\(question.id.uuidString).reply.json")
            let app = Task { try await post.give(.words("Blue."), to: question, within: .seconds(60)) }
            while !FileManager.default.fileExists(atPath: reply.path) { await Task.yield() }
            if isInHand {
                try FileManager.default.moveItem(at: reply, to: reply.appendingPathExtension("taken"))
            } else {
                try FileManager.default.removeItem(at: reply)
            }
            app.cancel()
            let given = await app.result
            XCTAssertThrowsError(try given.get()) { XCTAssertTrue($0 is QuestionPost.NotTaken) }
            XCTAssertEqual(files, [])
        }
    }

    func testAnAnswerThatCouldNotBeHandedOnHasNotArrived() async throws {
        let question = try question(), post = post
        var app: Task<Void, any Error>?
        do {
            _ = try await post.ask(question, for: .seconds(60), tell: {
                _ = post.takeQuestion(question.id)
                app = Task { try await post.give(.words("Blue."), to: question, within: .seconds(60)) }
            }, deliver: { _ in throw CocoaError(.fileWriteUnknown) })
            XCTFail("nobody could write it")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown) }
        app?.cancel()
        let given = await app?.result
        XCTAssertThrowsError(try given?.get()) { XCTAssertTrue($0 is QuestionPost.NotTaken) }
        XCTAssertEqual(files, [])
    }

    /// Ramble was starting and heard nothing yet. What a crash has left goes away then.
    func testAQuestionFromBeforeTheStartIsHeard() async throws {
        let question = try question(), post = post
        try LocalFile.ensurePrivateDirectory(at: support.appending(path: "Questions"))
        try LocalFile.writeOutOfBackup(Data("Blue.".utf8), to: support.appending(path: "Questions/\(UUID().uuidString).reply.json.taken"))
        let ending = try await post.ask(question, for: .zero, tell: {
            XCTAssertEqual(post.takeAll(), [question])
            XCTAssertEqual(files, [])
        })
        XCTAssertEqual(ending, .nobodyAnswered)
    }

    /// Any program can ask, so what it says is cut to what the window has room for, also where the app reads it.
    func testAQuestionIsOneShortLineThatSaysWhatItShows() throws {
        for nothing in [" \n\u{202E}", "\u{200D}", "\u{FE0F}"] {
            XCTAssertNil(SpokenQuestion(nothing, from: nil, asker: me))
            XCTAssertNil(try question(from: nothing).from)
        }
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
