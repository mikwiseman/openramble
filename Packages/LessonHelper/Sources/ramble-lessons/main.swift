import Foundation
import LessonQuiet
import LessonTeacher
import MLX
import VoiceLessons

guard lesson_shut_network() == 0 else {
    FileHandle.standardError.write(Data("the network could not be shut\n".utf8))
    exit(70)
}

switch CommandLine.arguments.dropFirst().first {
case nil:
    learn()
case "--check-network":
    // For the test of the finished program, scripts/smoke-installed-artifact.sh.
    let shut = isRefused("127.0.0.1") && isRefused("1.1.1.1")
    print(shut ? "network shut" : "network open")
    exit(shut ? 0 : 1)
case "--check-graphics":
    // Whether MLX finds its kernels beside the program: the slope of x * x at 3 is 6.
    let slope = grad { (x: MLXArray) in (x * x).sum() }(MLXArray([3] as [Float]))
    print(slope.item(Float.self) == 6 ? "graphics work" : "graphics are wrong")
    exit(slope.item(Float.self) == 6 ? 0 : 1)
default:
    exit(64)
}

/// Reads the job, teaches, and says how it ended. Nothing else is ever printed.
func learn() -> Never {
    let mouth = Mouth()
    guard let words = try? FileHandle.standardInput.readToEnd(), let job = try? JSONDecoder().decode(LessonJob.self, from: words) else {
        mouth.say(.done(.failed(reason: "job")))
        exit(65)
    }
    let leaving = Leaving(PersonalFolder(root: URL(fileURLWithPath: job.personal, isDirectory: true)))
    let outcome: LessonOutcome
    do {
        outcome = try Lesson(job: job, tell: mouth.say).run()
    } catch let LessonError.broken(reason) {
        outcome = .failed(reason: reason)
    } catch is TeacherError {
        outcome = .failed(reason: "teacher")
    } catch {
        // Its own words could hold a path.
        outcome = .failed(reason: "arithmetic")
    }
    leaving.isOver()
    mouth.say(.done(outcome))
    exit(0)
}

/// One message a line. A share is only worth a line when it has moved.
final class Mouth {
    private var last: (step: LessonMessage.Step, share: Double)?

    func say(_ message: LessonMessage) {
        if case let .working(step, share) = message {
            if let last, last.step == step, share < 1, share - last.share < 0.005 { return }
            last = (step, share)
        }
        guard var line = try? JSONEncoder().encode(message) else { return }
        line.append(UInt8(ascii: "\n"))
        // Whoever listened may be gone. `Leaving` notices.
        try? FileHandle.standardOutput.write(contentsOf: line)
    }
}

/// Ends the program when the app asks for it or is gone itself, and leaves nothing unfinished on the disk.
final class Leaving {
    private let sources: [any DispatchSourceProtocol]
    private let queue = DispatchQueue(label: "leaving")

    init(_ personal: PersonalFolder) {
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        let asked = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue), parent = getppid()
        let look = DispatchSource.makeTimerSource(queue: queue)
        look.schedule(deadline: .now() + 5, repeating: 5)
        let leave: @Sendable () -> Void = {
            personal.discard()
            _exit(0)
        }
        asked.setEventHandler(handler: leave)
        look.setEventHandler { if getppid() != parent { leave() } }
        sources = [asked, look]
        asked.activate()
        look.activate()
    }

    /// The version is in its place, or gone. From here on the program ends by itself.
    func isOver() { queue.sync { sources.forEach { $0.cancel() } } }
}

/// Whether the system forbids to call this address. A Mac that is merely
/// offline, or where nobody answers, does not count.
func isRefused(_ address: String) -> Bool {
    #if canImport(Darwin)
    let stream = SOCK_STREAM
    #else
    let stream = Int32(SOCK_STREAM.rawValue)
    #endif
    let line = socket(AF_INET, stream, 0)
    guard line >= 0 else { return errno == EPERM }
    defer { close(line) }
    _ = fcntl(line, F_SETFL, O_NONBLOCK)        // the answer to "may I" comes at once
    var to = sockaddr_in()
    to.sin_family = sa_family_t(AF_INET)
    to.sin_port = UInt16(443).bigEndian
    inet_pton(AF_INET, address, &to.sin_addr)
    let answer = withUnsafePointer(to: &to) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(line, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    return answer != 0 && errno == EPERM
}
