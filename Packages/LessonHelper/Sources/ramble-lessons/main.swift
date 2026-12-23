import Foundation
import LessonQuiet

guard lesson_shut_network() == 0 else {
    FileHandle.standardError.write(Data("the network could not be shut\n".utf8))
    exit(70)
}

switch CommandLine.arguments.dropFirst().first {
case "--check-network":
    // For the test of the finished program, scripts/smoke-installed-artifact.sh.
    let shut = isRefused("127.0.0.1") && isRefused("1.1.1.1")
    print(shut ? "network shut" : "network open")
    exit(shut ? 0 : 1)
default:
    exit(64)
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
