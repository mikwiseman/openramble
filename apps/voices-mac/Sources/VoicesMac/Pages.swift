import Foundation
import WebKit

/// Gives the window the app's own files, and what the ear hears as the body of
/// one long answer. It is all that the window can reach.
@MainActor
final class Pages: NSObject, WKURLSchemeHandler {
    static let scheme = "voices"
    /// To WebKit a page of localhost is as safe as one with https, and may keep things.
    /// Whoever has this app was invited: the page asks them to sign before they send.
    static let address = URL(string: "voices://localhost/index.html#invited")!

    private let folder: URL
    /// What is heard now.
    var stream: Stream?

    init(folder: URL) { self.folder = folder.standardizedFileURL.resolvingSymlinksInPath() }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        if url.path == "/ear", let stream { return stream.connect(task) }
        let file = folder.appending(path: url.path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"), let body = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return Self.answer(task, status: 404, headers: [:], body: Data())
        }
        let headers = ["Content-Type": Self.kinds[file.pathExtension] ?? "application/octet-stream", "Accept-Ranges": "bytes"]
        // Music is asked for in parts.
        guard let part = task.request.value(forHTTPHeaderField: "Range").flatMap({ Self.part($0, of: body.count) }) else {
            return Self.answer(task, status: 200, headers: headers, body: body)
        }
        let range = ["Content-Range": "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(body.count)"]
        Self.answer(task, status: 206, headers: headers.merging(range) { $1 }, body: body.subdata(in: part))
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stream?.leave(task)
    }

    static func answer(_ task: any WKURLSchemeTask, status: Int, headers: [String: String], body: Data) {
        begin(task, status: status, headers: headers.merging(["Content-Length": String(body.count)]) { $1 })
        task.didReceive(body)
        task.didFinish()
    }

    static func begin(_ task: any WKURLSchemeTask, status: Int, headers: [String: String]) {
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    }

    /// "bytes=100-199" and "bytes=100-", inside of `count` bytes.
    static func part(_ asked: String, of count: Int) -> Range<Int>? {
        guard let match = asked.wholeMatch(of: /bytes=(\d+)-(\d*)/), let first = Int(match.1), first < count else { return nil }
        return first ..< max(first + 1, min(count, (Int(match.2) ?? count - 1) + 1))
    }

    private static let kinds = [
        "html": "text/html; charset=utf-8", "js": "text/javascript", "css": "text/css", "json": "application/json",
        "svg": "image/svg+xml", "woff2": "font/woff2", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]
}

/// Sound on its way to the page. What is heard before the page asks for it waits.
@MainActor
final class Stream {
    private var task: (any WKURLSchemeTask)?
    private var waiting = Data()
    private var isOver = false

    func give(_ sound: Data) {
        if let task { task.didReceive(sound) } else if !isOver { waiting.append(sound) }
    }

    func connect(_ task: any WKURLSchemeTask) {
        Pages.begin(task, status: 200, headers: ["Content-Type": "application/octet-stream", "Cache-Control": "no-store"])
        if !waiting.isEmpty { task.didReceive(waiting) }
        waiting = Data()
        if isOver { task.didFinish() } else { self.task = task }
    }

    /// The page doesn't want it any more: WebKit allows no word to it after this.
    func leave(_ task: any WKURLSchemeTask) {
        if self.task === task { self.task = nil; isOver = true }
    }

    func end() {
        task?.didFinish()
        task = nil
        isOver = true
    }
}
