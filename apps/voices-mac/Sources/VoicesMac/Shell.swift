import AppKit
import WebKit

/// The window: the pages of web/voices, the ear that they listen with, the eye of
/// the two filmed rounds, and the Mac's share menu for the file that they make.
@MainActor
public final class Shell: NSObject {
    /// Gives a file away: the file, the words for saving it, and "share", "save" or "failed" for how it went, and nil when the person chose nothing.
    public typealias Give = @MainActor (URL, String, NSView) async -> String?

    public let view: WKWebView
    private let pages: Pages
    private let ear: any Ear
    private let eye: (any Eye)?
    private var shape: Shape?
    /// Keeps the screen on while somebody listens: nobody touches the Mac while they turn the phone.
    private var awake: (any NSObjectProtocol)?
    private let give: Give
    private let files: URL
    /// Files that the page has handed over, by their names, and nil for one that got lost on the way.
    private var arrived: [String: URL?] = [:]
    private var expected: [String: CheckedContinuation<URL?, Never>] = [:]
    private var names: [ObjectIdentifier: URL] = [:]

    /// Without an `eye` it is always the game.
    public init(pages folder: URL, ear: any Ear, eye: (any Eye)? = nil, talk: Bool = false, give: @escaping Give, store: WKWebsiteDataStore = .default()) {
        pages = Pages(folder: folder)
        (self.ear, self.eye, self.give) = (ear, eye, give)
        files = FileManager.default.temporaryDirectory.appending(path: talk ? "talk-files" : "voices-files")
        let setting = WKWebViewConfiguration()
        setting.websiteDataStore = store
        setting.setURLSchemeHandler(pages, forURLScheme: Pages.scheme)
        // The music goes on after a pause without another press.
        setting.mediaTypesRequiringUserActionForPlayback = []
        view = WKWebView(frame: .zero, configuration: setting)
        super.init()
        forget()
        setting.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "voices")
        view.navigationDelegate = self
        pages.sight = { eye?.sight }
        view.load(URLRequest(url: eye == nil ? Pages.address : talk ? Pages.talk : Pages.whisper))
    }

    /// Ends listening and looking, as when the microphone goes away: the page keeps what it has.
    public func hush() {
        ear.close()
        eye?.close()
        shape = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        pages.forgetFilm()
        pages.stream?.end()
        pages.stream = nil
    }

    /// Deletes every file that the page has made here. The page itself still has what it needs to make them again.
    public func forget() {
        arrived = [:]
        expected.values.forEach { $0.resume(returning: nil) }
        expected = [:]
        try? FileManager.default.removeItem(at: files)
    }

    private func listen(looks: Bool) async throws -> [String: Any] {
        hush()
        awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Somebody records")
        let stream = Stream()
        pages.stream = stream
        do {
            let shape = try await ear.open(
                hear: { sound, time in DispatchQueue.main.async { MainActor.assumeIsolated { stream.give(sound, at: time) } } },
                lost: { [weak self] in if self?.pages.stream === stream { self?.hush() } }
            )
            // Nobody wants this one any more, and another one may listen by now.
            guard pages.stream === stream else { throw EarTrouble.broken }
            self.shape = shape
            if looks, let eye {
                try await eye.open { [weak self] in if self?.pages.stream === stream { self?.hush() } }
                guard pages.stream === stream else { throw EyeTrouble.broken }
            }
            return ["rate": shape.rate, "channels": shape.channels, "lift": shape.lift, "model": Self.model]
        } catch {
            if pages.stream === stream { hush() }
            throw error
        }
    }

    /// Where this moment stands in the sound. What was heard until now arrives there a little later.
    private var now: Double? { place(of: ProcessInfo.processInfo.systemUptime) }

    private func place(of time: Double) -> Double? {
        shape.flatMap { pages.stream?.place(of: time, rate: Double($0.rate * $0.channels * 3)) }
    }

    private func film() throws {
        pages.forgetFilm()
        guard let eye else { throw EyeTrouble.notFound }
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try eye.film(into: files.appending(path: "\(UUID().uuidString).mp4"))
    }

    /// Ends the film, which the page then takes from `/film`. Its beginning is told as a place in the sound.
    private func cut() async throws -> [String: Any] {
        guard let eye else { throw EyeTrouble.notFound }
        let stream = pages.stream
        let film = try await eye.cut()
        // Somebody stopped meanwhile, and the next film may run by now: this one belongs to nobody.
        guard let stream, stream === pages.stream, let began = place(of: film.began) else {
            try? FileManager.default.removeItem(at: film.file)
            throw EyeTrouble.broken
        }
        pages.film = film.file
        return ["began": began, "seconds": film.seconds, "pictures": film.pictures, "width": film.width, "height": film.height, "faces": film.faces]
    }

    private func share(_ name: String, saveWords: String) async -> String? {
        // A file is given away once: under the same name another one can come later.
        let file: URL?
        if let known = arrived.removeValue(forKey: name) {
            file = known
        } else {
            // Asked twice for the same file, only the second one gets it.
            expected.removeValue(forKey: name)?.resume(returning: nil)
            file = await withCheckedContinuation { expected[name] = $0 }
        }
        guard let file else { return "failed" }
        return await give(file, saveWords, view)
    }

    /// `file` is nil when it got lost on the way: whoever asks for it then hears so at once.
    private func arrive(_ name: String, _ file: URL?) {
        if let waiting = expected.removeValue(forKey: name) {
            waiting.resume(returning: file)
        } else {
            arrived.updateValue(file, forKey: name)
        }
    }

    private static func name(of error: any Error) -> String {
        (error as? EarTrouble)?.rawValue ?? (error as? EyeTrouble ?? .broken).rawValue
    }

    /// Such as "Mac16,8": which Mac has which microphones.
    private static let model: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }()
}

extension Shell: WKScriptMessageHandlerWithReply {
    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, let asked = message.body as? [String: Any], let what = asked["ask"] as? String else { return (nil, "TypeError") }
        switch what {
        case "listen":
            do {
                return try await (listen(looks: asked["look"] as? Bool == true), nil)
            } catch {
                return (nil, Self.name(of: error))
            }
        case "now":
            return (now ?? NSNull(), nil)
        case "film", "cut":
            do {
                guard what == "cut" else { try film(); return (NSNull(), nil) }
                return try await (cut(), nil)
            } catch {
                return (nil, Self.name(of: error))
            }
        case "stop":
            hush()
            return (NSNull(), nil)
        case "forget":
            forget()
            return (NSNull(), nil)
        case "share":
            guard let name = asked["name"] as? String else { return (nil, "TypeError") }
            return (await share(name, saveWords: asked["save"] as? String ?? "") ?? NSNull(), nil)
        default:
            return (nil, "TypeError")
        }
    }
}

extension Shell: WKNavigationDelegate, WKDownloadDelegate {
    /// Nothing but the app's own pages opens here, and a file that a page made is taken from it.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return action.request.url?.scheme == "blob" ? .download : .cancel }
        return action.request.url?.scheme == Pages.scheme ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        // Each in a folder of its own: the name stays as it is, also the second time.
        let folder = files.appending(path: UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            arrive(suggestedFilename, nil)
            return nil
        }
        let file = folder.appending(path: suggestedFilename)
        names[ObjectIdentifier(download)] = file
        return file
    }

    public func downloadDidFinish(_ download: WKDownload) {
        if let file = names.removeValue(forKey: ObjectIdentifier(download)) { arrive(file.lastPathComponent, file) }
    }

    public func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if let file = names.removeValue(forKey: ObjectIdentifier(download)) { arrive(file.lastPathComponent, nil) }
    }

    /// The page's own process died: what was said is on the disk, and the page finds it there.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        hush()
        webView.reload()
    }
}
