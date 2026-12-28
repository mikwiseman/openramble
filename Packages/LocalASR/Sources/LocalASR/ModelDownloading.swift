import DictationCore
import Foundation

/// Upload one file.
///
/// Logged for the sake of tests: the real network does not participate in them, but the entire
/// installation logic - states, checks, atomic move - is checked for
/// dummy bootloader.
public protocol ModelDownloading: Sendable {
    /// Download the file at the address to a temporary location and return the path to it.
    ///
    /// - Parameter onProgress: how many bytes of this file have already been received.
    func download(
        from url: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL

    /// Deletes what earlier downloads left that ended with the app, up to 1 GB
    /// each. Before the free space is counted: otherwise a download that was cut
    /// off takes the space that its own next try needs.
    func removeAbandoned()
}

extension ModelDownloading {
    public func removeAbandoned() {}
}

public enum ModelDownloadError: Error, Sendable, Equatable {
    case network(String)
    case httpStatus(Int)
    case unapprovedURL(String)
    case unexpectedSize(expected: Int64, actual: Int64)
    /// The bytes arrived but this Mac could not keep them.
    ///
    /// Separate from `.network` because the remedy is the opposite one. A
    /// network failure is worth another attempt; a full disk is not — every
    /// retry pulls the file again and fills the disk again. Before this case
    /// existed a disk that filled at 90% of the 425 MB encoder cost six
    /// attempts and roughly 2.7 GB of downloads before failing, and the user
    /// was told the network was at fault.
    case localWriteFailed(String)
    /// The bytes arrived intact in size but wrong in content.
    ///
    /// Raised by the store, not the downloader: only the store knows the
    /// manifest checksum. It lives here so the source-walking loop can treat it
    /// as a reason to try the mirror, which is exactly what the mirror is for.
    case corruptContent(String)
    case cancelled
}

/// What a person reads on the card: the reason, not Swift's name for it.
extension ModelDownloadError: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .network(reason), let .localWriteFailed(reason), let .corruptContent(reason): reason
        case let .httpStatus(code): "HTTP \(code)"
        case let .unapprovedURL(address): L10n.tr("unapproved address: %@", address)
        case let .unexpectedSize(expected, actual): L10n.tr(
            "%@ bytes instead of %@", String(actual), String(expected)
        )
        case .cancelled: "cancelled"
        }
    }
}

/// A dropped transfer plus whatever bytes were already written to disk.
///
/// Internal on purpose: callers see a plain `ModelDownloadError`. Partial-file
/// continuation is a detail of how this downloader recovers, not part of the
/// contract.
private struct ResumableFailure: Error {
    let underlying: any Error
    let bytesOnDisk: Int64
    let validator: String?
}

/// Clean network surface policy model download.
public struct ModelDownloadPolicy: Sendable {
    private let testLoopbackPort: Int?

    public init() {
        self.testLoopbackPort = nil
    }

    private init(testLoopbackPort: Int?) {
        self.testLoopbackPort = testLoopbackPort
    }

    /// Loopback-only test policy restricted to `http://127.0.0.1:<port>/...`
    /// for offline integration tests against a local server inside `LocalASRTests`.
    static func loopbackForTesting(port: Int) -> ModelDownloadPolicy {
        ModelDownloadPolicy(testLoopbackPort: port)
    }

    public func allows(_ url: URL) -> Bool {
        if let port = testLoopbackPort {
            return url.scheme?.lowercased() == "http"
                && url.host()?.lowercased() == "127.0.0.1"
                && url.port == port
        }
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else {
            return false
        }
        return host == "huggingface.co"
            || host.hasSuffix(".huggingface.co")
            || host == "hf.co"
            || host.hasSuffix(".hf.co")
            || host == "github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
    }

    public func validate(_ url: URL) throws {
        guard allows(url) else {
            throw ModelDownloadError.unapprovedURL(url.host() ?? url.absoluteString)
        }
    }
}

/// Loader on top of URLSession.
///
/// The only place in the project - together with the Sparkle wrapper - where at all
/// allow network call. This is checked in CI.
///
/// The file is streamed directly to disk in chunks without keeping it in memory.
/// When a connection drops mid-transfer, the next attempt resumes from the exact
/// byte offset already on disk with HTTP `Range` + `If-Range`.
public final class URLSessionModelDownloader: NSObject, ModelDownloading, @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let policy: ModelDownloadPolicy
    private let temporaryDirectory: URL?
    private let resumePauses: [Duration]

    public convenience init(
        configuration: URLSessionConfiguration? = nil,
        policy: ModelDownloadPolicy = ModelDownloadPolicy()
    ) {
        self.init(configuration: configuration, policy: policy, temporaryDirectory: nil)
    }

    init(
        configuration: URLSessionConfiguration? = nil,
        policy: ModelDownloadPolicy = ModelDownloadPolicy(),
        temporaryDirectory: URL? = nil,
        resumePauses: [Duration] = URLSessionModelDownloader.resumePauses
    ) {
        self.policy = policy
        self.temporaryDirectory = temporaryDirectory
        self.resumePauses = resumePauses
        if let configuration {
            self.configuration = configuration
        } else {
            let configuration = URLSessionConfiguration.default
            // The user explicitly starts this large download after seeing its size.
            // Waiting for a different network leaves onboarding stuck at zero bytes and
            // also prevents the GitHub fallback from being tried. Start on the current
            // network, including hotspots and Low Data Mode, or fail so the UI can retry.
            configuration.waitsForConnectivity = false
            configuration.allowsExpensiveNetworkAccess = true
            configuration.allowsConstrainedNetworkAccess = true
            configuration.timeoutIntervalForResource = 3600
            self.configuration = configuration
        }
        super.init()
    }

    private func resolvedTemporaryDirectory() -> URL {
        if let temporaryDirectory {
            return temporaryDirectory
        }
        let systemTemp = FileManager.default.temporaryDirectory
        if FileManager.default.isWritableFile(atPath: systemTemp.path) {
            return systemTemp
        }
        if let envTemp = ProcessInfo.processInfo.environment["TMPDIR"],
           !envTemp.isEmpty,
           FileManager.default.isWritableFile(atPath: envTemp) {
            return URL(fileURLWithPath: envTemp, isDirectory: true)
        }
        return systemTemp
    }

    /// Did this fail because the bytes could not be written here?
    ///
    /// URLSession reports both "the server went away" and "I could not save
    /// the file" through the same channel, and telling them apart is the only
    /// way to stop retrying a full disk.
    static func isLocalWriteFailure(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code == NSURLErrorCannotWriteToFile
                || nsError.code == NSURLErrorCannotCreateFile
                || nsError.code == NSURLErrorCannotMoveFile
                || nsError.code == NSURLErrorCannotRemoveFile
        }
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileWriteOutOfSpaceError
                || nsError.code == NSFileWriteNoPermissionError
                || nsError.code == NSFileWriteVolumeReadOnlyError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOSPC) || nsError.code == Int(EDQUOT)
        }
        return false
    }

    /// Parse an RFC 9110 `Content-Range: bytes <start>-<end>/<total|*>` header.
    static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64?)? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let slashParts = spec.split(separator: "/", maxSplits: 1)
        guard slashParts.count == 2 else { return nil }
        let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1)
        guard rangeParts.count == 2,
              let start = Int64(rangeParts[0]),
              let end = Int64(rangeParts[1]),
              start >= 0,
              end >= start
        else { return nil }
        let totalToken = String(slashParts[1])
        let total: Int64?
        if totalToken == "*" {
            total = nil
        } else if let parsedTotal = Int64(totalToken), parsedTotal > end {
            total = parsedTotal
        } else {
            return nil
        }
        return (start, end, total)
    }

    /// How long to wait each time before a dropped transfer is picked up again.
    /// Together more than a minute: a Mac needs that to find its network after it
    /// slept, or after the person carried it to another one. Up to 1 GB is at
    /// stake, and without the pauses all tries were over in a moment.
    ///
    /// Only ever used when bytes were actually saved to disk so the next
    /// request can ask for `Range: bytes=<offset>-`. Blind re-dialling belongs
    /// to the layer above, which also knows about the mirror.
    static let resumePauses: [Duration] = [
        .zero, .seconds(2), .seconds(5), .seconds(10), .seconds(20), .seconds(30),
    ]

    /// A line that drops again and again still gets there: whoever brought this
    /// much since the last drop has all the tries before him again.
    private static let bytesThatCount: Int64 = 1_000_000

    public func download(
        from url: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        try policy.validate(url)
        guard expectedBytes > 0 else {
            throw ModelDownloadError.unexpectedSize(expected: expectedBytes, actual: 0)
        }

        let tempDir = resolvedTemporaryDirectory()
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            throw ModelDownloadError.localWriteFailed(error.localizedDescription)
        }

        let partialURL = tempDir.appending(
            path: "\(Self.partialPrefix)\(getpid())-\(UUID().uuidString)", directoryHint: .notDirectory
        )

        // The encoder is 445 MB and language helpers are ~900 MB. Measured on a
        // real flaky link: a transfer dropped near the end, and starting from
        // zero threw away minutes of download. Keeping the partial file on disk
        // lets the next attempt send `Range: bytes=<offset>-` and pick up where
        // the bytes stopped instead of from nothing.
        var bytesOnDisk: Int64 = 0
        var validator: String?
        var pauses = resumePauses[...]

        while true {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: partialURL)
                throw ModelDownloadError.cancelled
            }
            do {
                return try await attempt(
                    url: url,
                    expectedBytes: expectedBytes,
                    partialURL: partialURL,
                    resumeOffset: bytesOnDisk,
                    validator: validator,
                    onProgress: onProgress
                )
            } catch let error as ResumableFailure {
                // No bytes on disk means nothing to continue from. Re-dialling
                // here would duplicate the retry above without saving a single
                // byte, so remove any empty file and hand the failure over.
                guard error.bytesOnDisk > 0, error.bytesOnDisk < expectedBytes else {
                    try? FileManager.default.removeItem(at: partialURL)
                    throw error.underlying
                }
                if error.bytesOnDisk - bytesOnDisk >= Self.bytesThatCount { pauses = resumePauses[...] }
                bytesOnDisk = error.bytesOnDisk
                validator = error.validator
                guard let pause = pauses.popFirst() else {
                    try? FileManager.default.removeItem(at: partialURL)
                    throw error.underlying
                }
                do {
                    try await Task.sleep(for: pause)
                } catch {
                    try? FileManager.default.removeItem(at: partialURL)
                    throw ModelDownloadError.cancelled
                }
            } catch {
                try? FileManager.default.removeItem(at: partialURL)
                throw error
            }
        }
    }

    private static let partialPrefix = "wai-model-"

    public func removeAbandoned() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: resolvedTemporaryDirectory(), includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where Self.isAbandoned(file) { try? FileManager.default.removeItem(at: file) }
    }

    /// Whether the program that wrote `file` is gone. Files of older versions don't
    /// name it, and then ten minutes without a new byte say the same.
    private static func isAbandoned(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        guard name.hasPrefix(partialPrefix) else { return false }
        let parts = name.dropFirst(partialPrefix.count).split(separator: "-")
        if parts.count == 6, let program = pid_t(parts[0]), program > 0, kill(program, 0) != 0, errno == ESRCH { return true }
        let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return changed.map { $0.timeIntervalSinceNow < -600 } ?? false
    }

    /// One transfer: either from scratch, or continuing a dropped one via HTTP Range.
    private func attempt(
        url: URL,
        expectedBytes: Int64,
        partialURL: URL,
        resumeOffset: Int64,
        validator: String?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        // The delegate is assigned to the session, not to the task, so progress
        // tracks real bytes received in every chunk.
        let observer = DownloadObserver(
            expectedBytes: expectedBytes,
            partialURL: partialURL,
            resumeOffset: resumeOffset,
            policy: policy,
            onProgress: onProgress
        )
        let session = URLSession(configuration: configuration, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if resumeOffset > 0 {
            request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
            if let validator {
                request.setValue(validator, forHTTPHeaderField: "If-Range")
            }
        }

        let task = session.dataTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                observer.attach(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Streams one HTTP transfer directly into `partialURL`.
private final class DownloadObserver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let expectedBytes: Int64
    private let partialURL: URL
    private let resumeOffset: Int64
    private let policy: ModelDownloadPolicy
    private let onProgress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, any Error>?
    private var pendingResult: Result<URL, any Error>?
    private var finished = false

    // Touched strictly on URLSession's serial delegate queue.
    private var fileHandle: FileHandle?
    private var bytesWritten: Int64
    private var validator: String?

    init(
        expectedBytes: Int64,
        partialURL: URL,
        resumeOffset: Int64,
        policy: ModelDownloadPolicy,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) {
        self.expectedBytes = expectedBytes
        self.partialURL = partialURL
        self.resumeOffset = resumeOffset
        self.policy = policy
        self.onProgress = onProgress
        self.bytesWritten = resumeOffset
    }

    func attach(_ continuation: CheckedContinuation<URL, any Error>) {
        lock.lock()
        if let pendingResult {
            self.pendingResult = nil
            lock.unlock()
            continuation.resume(with: pendingResult)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    private func closeFileHandle() {
        if let handle = fileHandle {
            try? handle.close()
            fileHandle = nil
        }
    }

    /// Return a terminal failure with zero resumable bytes so the caller hands
    /// it straight up without retrying.
    private func finishTerminal(_ error: any Error) {
        closeFileHandle()
        finish(.failure(ResumableFailure(underlying: error, bytesOnDisk: 0, validator: nil)))
    }

    private func finish(_ result: Result<URL, any Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil {
            self.pendingResult = result
        }
        lock.unlock()
        continuation?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, policy.allows(url) else {
            finishTerminal(ModelDownloadError.unapprovedURL(request.url?.host() ?? L10n.tr("unknown address")))
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        willCacheResponse proposedResponse: CachedURLResponse,
        completionHandler: @escaping (CachedURLResponse?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        if let http, !(200...299).contains(http.statusCode) {
            finishTerminal(ModelDownloadError.httpStatus(http.statusCode))
            completionHandler(.cancel)
            return
        }

        if let http {
            if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                validator = etag
            } else if let modified = http.value(forHTTPHeaderField: "Last-Modified"), !modified.isEmpty {
                validator = modified
            }
        }

        let isPartial = http?.statusCode == 206
        if !isPartial,
           response.expectedContentLength >= 0,
           response.expectedContentLength != expectedBytes {
            finishTerminal(ModelDownloadError.unexpectedSize(
                expected: expectedBytes,
                actual: response.expectedContentLength
            ))
            completionHandler(.cancel)
            return
        }

        if isPartial, resumeOffset > 0,
           let contentRange = http?.value(forHTTPHeaderField: "Content-Range") {
            guard let parsed = URLSessionModelDownloader.parseContentRange(contentRange) else {
                finishTerminal(ModelDownloadError.network(L10n.tr("invalid Content-Range header")))
                completionHandler(.cancel)
                return
            }
            if let total = parsed.total, total != expectedBytes {
                finishTerminal(ModelDownloadError.unexpectedSize(expected: expectedBytes, actual: total))
                completionHandler(.cancel)
                return
            }
            guard parsed.start == resumeOffset else {
                finishTerminal(ModelDownloadError.network(L10n.tr(
                    "server resumed at byte %@ instead of %@", String(parsed.start), String(resumeOffset)
                )))
                completionHandler(.cancel)
                return
            }
        }

        do {
            try prepareOutputFile(appending: isPartial && resumeOffset > 0)
        } catch {
            finishTerminal(ModelDownloadError.localWriteFailed(error.localizedDescription))
            completionHandler(.cancel)
            return
        }

        completionHandler(.allow)
    }

    private func prepareOutputFile(appending: Bool) throws {
        let fm = FileManager.default
        if appending, fm.fileExists(atPath: partialURL.path) {
            let handle = try FileHandle(forUpdating: partialURL)
            try handle.truncate(atOffset: UInt64(resumeOffset))
            try handle.seek(toOffset: UInt64(resumeOffset))
            fileHandle = handle
            bytesWritten = resumeOffset
        } else {
            if !fm.fileExists(atPath: partialURL.path) {
                guard fm.createFile(atPath: partialURL.path, contents: nil) else {
                    throw NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSFileWriteNoPermissionError,
                        userInfo: [NSLocalizedDescriptionKey: L10n.tr("couldn't create temporary download file")]
                    )
                }
            }
            let handle = try FileHandle(forWritingTo: partialURL)
            try handle.truncate(atOffset: 0)
            fileHandle = handle
            bytesWritten = 0
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        guard !data.isEmpty else { return }
        let nextTotal = bytesWritten + Int64(data.count)
        guard nextTotal <= expectedBytes else {
            dataTask.cancel()
            finishTerminal(ModelDownloadError.unexpectedSize(expected: expectedBytes, actual: nextTotal))
            return
        }
        guard let handle = fileHandle else {
            dataTask.cancel()
            finishTerminal(ModelDownloadError.localWriteFailed(L10n.tr("temporary download file was not open")))
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            dataTask.cancel()
            finishTerminal(ModelDownloadError.localWriteFailed(error.localizedDescription))
            return
        }
        bytesWritten = nextTotal
        onProgress(bytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        closeFileHandle()

        if let error {
            if (error as? URLError)?.code == .cancelled {
                finishTerminal(ModelDownloadError.cancelled)
                return
            }
            if URLSessionModelDownloader.isLocalWriteFailure(error) {
                finishTerminal(ModelDownloadError.localWriteFailed(error.localizedDescription))
                return
            }
            finish(.failure(ResumableFailure(
                underlying: ModelDownloadError.network(error.localizedDescription),
                bytesOnDisk: bytesWritten,
                validator: validator
            )))
            return
        }

        let actual: Int64
        do {
            let values = try partialURL.resourceValues(forKeys: [.fileSizeKey])
            actual = Int64(values.fileSize ?? -1)
        } catch {
            finishTerminal(ModelDownloadError.network(error.localizedDescription))
            return
        }
        guard actual == expectedBytes else {
            finishTerminal(ModelDownloadError.unexpectedSize(expected: expectedBytes, actual: actual))
            return
        }
        finish(.success(partialURL))
    }
}

extension Error {
    /// For the store, which must not name anything that reaches the network.
    var isLocalWriteFailure: Bool { URLSessionModelDownloader.isLocalWriteFailure(self) }
}
