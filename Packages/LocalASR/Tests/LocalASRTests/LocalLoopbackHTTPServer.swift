import Darwin
import Foundation

/// Minimal HTTP/1.1 loopback server bound strictly to `127.0.0.1:0` for offline
/// integration tests of model downloads, HTTP `Range` resume, checksum failure,
/// cancellation, and preflight disk checks.
///
/// Always shut down via `stop()` (and `deinit`) so no socket or thread stays
/// running when a test ends.
final class LocalLoopbackHTTPServer: @unchecked Sendable {
    struct Route: Sendable {
        var data: Data
        var etag: String
        /// When set, the very first request for this path writes only this many
        /// body bytes after declaring the full `Content-Length`, then drops the
        /// TCP connection so the client must resume with `Range: bytes=<N>-`.
        var dropFirstAttemptAfterBytes: Int?
        /// How many tries to go on after that are hung up on without a word, as by
        /// a network that isn't back yet.
        var silentResumes = 0
        /// When set, flips one byte at this index so size matches while SHA-256
        /// fails verification.
        var corruptByteIndex: Int?
        /// Optional pause between 4 KB chunks (milliseconds) for cancel tests.
        var delayPerChunkMilliseconds: Int

        init(
            data: Data,
            etag: String = "\"v1\"",
            dropFirstAttemptAfterBytes: Int? = nil,
            corruptByteIndex: Int? = nil,
            delayPerChunkMilliseconds: Int = 0
        ) {
            self.data = data
            self.etag = etag
            self.dropFirstAttemptAfterBytes = dropFirstAttemptAfterBytes
            self.corruptByteIndex = corruptByteIndex
            self.delayPerChunkMilliseconds = delayPerChunkMilliseconds
        }
    }

    struct RecordedRequest: Sendable, Equatable {
        let method: String
        let path: String
        let rangeHeader: String?
        let ifRangeHeader: String?
    }

    let port: Int

    private let listenFD: Int32
    private let lock = NSLock()
    private var routes: [String: Route]
    private var requestHistory: [RecordedRequest] = []
    private var perPathAttempts: [String: Int] = [:]
    private var isStopped = false
    private var workerThread: Thread?
    private let stoppedSemaphore = DispatchSemaphore(value: 0)

    init(routes: [String: Route]) throws {
        self.routes = routes

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &boundLen)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        self.listenFD = fd
        self.port = Int(UInt16(bigEndian: bound.sin_port))

        let thread = Thread { [weak self] in
            self?.serveLoop()
        }
        thread.name = "LocalLoopbackHTTPServer-\(port)"
        self.workerThread = thread
        thread.start()
    }

    deinit {
        stop()
    }

    func url(for path: String) -> URL {
        let normalized = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: "http://127.0.0.1:\(port)\(normalized)")!
    }

    var requests: [RecordedRequest] {
        lock.withLock { requestHistory }
    }

    var requestCount: Int {
        lock.withLock { requestHistory.count }
    }

    func stop() {
        let alreadyStopped: Bool = lock.withLock {
            if isStopped { return true }
            isStopped = true
            return false
        }
        guard !alreadyStopped else { return }
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        _ = stoppedSemaphore.wait(timeout: .now() + .seconds(2))
        workerThread = nil
    }

    private func shouldStop() -> Bool {
        lock.withLock { isStopped }
    }

    private func serveLoop() {
        defer { stoppedSemaphore.signal() }

        while !shouldStop() {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 50)
            if ready <= 0 {
                continue
            }
            if shouldStop() { break }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                continue
            }
            handleConnection(clientFD)
        }
    }

    private func handleConnection(_ clientFD: Int32) {
        defer {
            Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
        }

        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard let request = readRequest(from: clientFD) else {
            return
        }

        let (route, attempt): (Route?, Int) = lock.withLock {
            requestHistory.append(request)
            let count = (perPathAttempts[request.path] ?? 0) + 1
            perPathAttempts[request.path] = count
            return (routes[request.path], count)
        }

        guard let route else {
            let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = writeAll(fd: clientFD, data: Data(response.utf8))
            return
        }

        var payload = route.data
        if let corruptIndex = route.corruptByteIndex, corruptIndex >= 0, corruptIndex < payload.count {
            payload[corruptIndex] ^= 0xFF
        }

        let rangeStart = parseRangeStart(request.rangeHeader, ifRange: request.ifRangeHeader, etag: route.etag, total: payload.count)
        let shouldDropEarly = attempt == 1 && route.dropFirstAttemptAfterBytes != nil && rangeStart == nil

        if let start = rangeStart {
            guard attempt > 1 + route.silentResumes else { return }
            let slice = payload.subdata(in: start..<payload.count)
            let headers = [
                "HTTP/1.1 206 Partial Content",
                "Content-Length: \(slice.count)",
                "Content-Range: bytes \(start)-\(payload.count - 1)/\(payload.count)",
                "Accept-Ranges: bytes",
                "ETag: \(route.etag)",
                "Connection: close",
                "",
                "",
            ].joined(separator: "\r\n")
            guard writeAll(fd: clientFD, data: Data(headers.utf8)) else { return }
            streamBody(fd: clientFD, data: slice, delayMs: route.delayPerChunkMilliseconds)
            return
        }

        let headers = [
            "HTTP/1.1 200 OK",
            "Content-Length: \(payload.count)",
            "Accept-Ranges: bytes",
            "ETag: \(route.etag)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        guard writeAll(fd: clientFD, data: Data(headers.utf8)) else { return }

        if shouldDropEarly, let dropAfter = route.dropFirstAttemptAfterBytes {
            let prefixCount = min(max(1, dropAfter), payload.count - 1)
            _ = writeAll(fd: clientFD, data: payload.subdata(in: 0..<prefixCount))
            // Give URLSession a moment to drain the headers and prefix bytes
            // into didReceive(_:data:) before dropping the socket mid-stream.
            usleep(60_000)
            return
        }

        streamBody(fd: clientFD, data: payload, delayMs: route.delayPerChunkMilliseconds)
    }

    private func streamBody(fd: Int32, data: Data, delayMs: Int) {
        if delayMs <= 0 {
            _ = writeAll(fd: fd, data: data)
            return
        }
        let chunkSize = 4096
        var offset = 0
        while offset < data.count && !shouldStop() {
            let end = min(offset + chunkSize, data.count)
            guard writeAll(fd: fd, data: data.subdata(in: offset..<end)) else { return }
            offset = end
            usleep(useconds_t(delayMs * 1000))
        }
    }

    private func readRequest(from fd: Int32) -> RecordedRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let marker = Data("\r\n\r\n".utf8)

        while buffer.count < 65_536 {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(chunk, count: n)
            if buffer.range(of: marker) != nil { break }
        }
        guard let text = String(data: buffer, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])

        var rangeHeader: String?
        var ifRangeHeader: String?
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "range" { rangeHeader = value }
            if name == "if-range" { ifRangeHeader = value }
        }
        return RecordedRequest(
            method: method,
            path: path,
            rangeHeader: rangeHeader,
            ifRangeHeader: ifRangeHeader
        )
    }

    private func parseRangeStart(_ header: String?, ifRange: String?, etag: String, total: Int) -> Int? {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return nil }
        if let ifRange, !ifRange.isEmpty, ifRange != etag {
            return nil
        }
        let spec = header.dropFirst(6)
        guard let dash = spec.firstIndex(of: "-") else { return nil }
        guard let start = Int(spec[..<dash]), start > 0, start < total else { return nil }
        return start
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < data.count {
                let n = Darwin.send(fd, base.advanced(by: written), data.count - written, 0)
                if n <= 0 { return false }
                written += n
            }
            return true
        }
    }
}
