import Foundation
import VoiceLessons

/// What comes from a running lesson, of the voice (`LessonMessage`) or of the lips (`LipLessonMessage`).
enum HelperNews<Message: Equatable & Sendable>: Equatable, Sendable {
    case said(Message)
    /// The helper is gone, and this is the last news. Zero if it ended well.
    case gone(status: Int32)
}

/// A lesson that is running somewhere else.
@MainActor
protocol LessonRun<Message>: AnyObject {
    associatedtype Message: Equatable & Sendable
    var news: AsyncStream<HelperNews<Message>> { get }
    /// Stands still at once and keeps what it has.
    func pause()
    func goOn()
    /// Ends for good, also while it stands still.
    func end()
}

/// The messages in what the helper writes. A line can come in pieces. One that
/// is no message is passed over: that the helper ended is noticed either way.
struct HelperLines<Message: Decodable> {
    private static var longest: Int { 1 << 16 }
    private var rest = Data()

    mutating func take(_ bytes: Data) -> [Message] {
        rest.append(bytes)
        var messages: [Message] = []
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
            if let message = try? JSONDecoder().decode(Message.self, from: Data(rest[..<end])) {
                messages.append(message)
            }
            rest = Data(rest[rest.index(after: end)...])
        }
        if rest.count > Self.longest { rest = Data() }
        return messages
    }
}

/// `ramble-lessons`, the program beside the app that does the learning.
///
/// A process of its own: it takes 4 GB of memory while it works, and whatever
/// goes wrong in it never touches a dictation. A lesson of the voice runs at the
/// lowest priority, and the kernel holds it still while the person needs the Mac
/// for Ramble. For one of the lips somebody sits there and waits.
@MainActor
final class HelperProcess<Message: Codable & Equatable & Sendable>: LessonRun {
    /// `nil` on an Intel Mac and in a build without the helper. Then the app
    /// has nothing to offer.
    static var program: URL? {
        #if arch(arm64)
            guard let program = Bundle.main.url(forAuxiliaryExecutable: "ramble-lessons"),
                  FileManager.default.isExecutableFile(atPath: program.path) else { return nil }
            return program
        #else
            return nil
        #endif
    }

    let news: AsyncStream<HelperNews<Message>>
    private let process = Process()

    /// The job goes through a pipe and is written to no file.
    init(
        program: URL, arguments: [String] = [], job: some Encodable, quality: QualityOfService = .background
    ) throws {
        let words = try JSONEncoder().encode(job)
        let input = Pipe(), output = Pipe()
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = quality
        // A helper that ends before it has read its job is an error here, not
        // the signal that would end Ramble too.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (news, teller) = AsyncStream.makeStream(of: HelperNews<Message>.self)
        self.news = news
        // Not waitUntilExit, which wants a run loop and can miss the exit.
        let exit = Exit()
        process.terminationHandler = { exit.came(with: $0.terminationStatus) }
        try process.run()

        // It waits for the helper most of the time, for an hour or longer, and
        // so it is a thread and no task: those are few and shared.
        let thread = Thread {
            try? input.fileHandleForWriting.write(contentsOf: words)
            try? input.fileHandleForWriting.close()
            var lines = HelperLines<Message>()
            while case let bytes = output.fileHandleForReading.availableData, !bytes.isEmpty {
                for message in lines.take(bytes) { teller.yield(.said(message)) }
            }
            teller.yield(.gone(status: exit.status()))
            teller.finish()
        }
        thread.name = "Ramble lesson"
        thread.qualityOfService = .utility
        thread.start()
    }

    func pause() { send(SIGSTOP) }
    func goOn() { send(SIGCONT) }

    /// Asks first. Whoever stands still hears it only when going on.
    func end() {
        send(SIGTERM)
        send(SIGCONT)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.send(SIGKILL)
        }
    }

    private func send(_ signal: Int32) {
        guard process.isRunning else { return }
        kill(process.processIdentifier, signal)
    }
}

typealias LessonNews = HelperNews<LessonMessage>
typealias LessonLines = HelperLines<LessonMessage>
typealias LessonProcess = HelperProcess<LessonMessage>
typealias LipLessonProcess = HelperProcess<LipLessonMessage>

/// Hands the exit status to the thread that has read the last line.
private final class Exit: @unchecked Sendable {
    private let arrived = DispatchSemaphore(value: 0)
    private var value: Int32 = 0

    func came(with status: Int32) {
        value = status
        arrived.signal()
    }

    /// Waits for it. Asked once.
    func status() -> Int32 {
        arrived.wait()
        return value
    }
}
