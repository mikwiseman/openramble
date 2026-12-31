import UIKit
import WebKit

/// The keyboard's microphone.
///
/// iOS gives a keyboard no microphone of its own: its audio session cannot
/// record. A web view can. So the keyboard keeps one, a point wide and out of
/// sight, showing the page written at the foot of this file. The page asks for
/// the microphone and hands every stretch of sound it hears to the keyboard,
/// which writes the words with its own engine.
///
/// **This is the one file in the keyboard that names a web view, and the web
/// view reaches nothing.** The page is a constant here, loaded from that
/// constant and never from an address. Its content policy forbids every load
/// (`default-src 'none'`). The view refuses every navigation but that first
/// one, keeps no cookies, cache or storage, and grants one permission only:
/// the microphone, to this page. `scripts/check-network-surface.sh` holds the
/// file to this.
@MainActor
final class WebMicrophone: NSObject {
    /// How much quieter a voice arrives here than in the app, in decibels: the
    /// page gets the sound without the system's voice processing.
    static let quieter = 22.0

    enum Failure: Error, Equatable {
        /// The page could not have the microphone. The reason is the system's
        /// name for it, such as "NotAllowedError".
        case refused(String)
        /// No sound came in time.
        case silent
    }

    /// Sound as it is heard: one channel, at `rate` samples a second.
    var onSound: (([Float], Double) -> Void)?
    /// The microphone went away while it was live: a call, or the system.
    var onEnd: (() -> Void)?
    #if DEBUG
    /// A recording the page plays to itself in place of the microphone, so
    /// the whole path can be run in the Simulator without one.
    var replay: Data?
    #endif

    private enum State {
        case idle
        case starting(CheckedContinuation<Void, any Error>)
        case live
        case stopping(CheckedContinuation<Void, Never>)
    }

    /// Made when it is first needed (`attach`): the keyboard owns nothing
    /// slower to make, and its keys come first.
    private var view: WKWebView?
    private let ear = Ear()
    private var state = State.idle
    private var isLoaded = false
    private var startsWhenLoaded = false
    /// Counts starts and stops, so a wait that ran out knows whether it is
    /// still the one being waited for.
    private var attempt = 0
    private var heartbeat: Task<Void, Never>?

    /// The page's messages arrive under this name.
    private static let channel = "microphone"
    /// The page's own address, which makes it a secure page, as the microphone
    /// requires. Nothing is ever fetched from it: `.invalid` is a name that is
    /// reserved never to exist.
    private static let address = URL(string: "https://keyboard.openramble.invalid/")!
    /// How long the page may take to hand over its last sound.
    private static let lastSound: Duration = .milliseconds(300)

    /// Puts the page in the keyboard's window, where the system lets it hear.
    /// Once: the page then stays for as long as the keyboard lives.
    func attach(to parent: UIView) {
        guard view == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        // The person's press on the red block is the gesture; the page has none.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(ear, name: Self.channel)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        ear.microphone = self
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.uiDelegate = self
        view.navigationDelegate = self
        self.view = view
        parent.insertSubview(view, at: 0)
        view.loadHTMLString(Self.page, baseURL: Self.address)
    }

    /// Asked to open, and no sound has arrived yet.
    var isOpening: Bool {
        if case .starting = state { true } else { false }
    }

    /// Opens the microphone, and returns when the first sound has arrived, so
    /// what the keyboard then shows as listening is listening. The page must
    /// be put up first (`attach`); it need not be loaded yet.
    func start(patience: Duration) async throws {
        guard case .idle = state else { return }
        attempt += 1
        let attempt = attempt
        try await withCheckedThrowingContinuation { continuation in
            state = .starting(continuation)
            if isLoaded { open() } else { startsWhenLoaded = true }
            Task { [weak self] in
                try? await Task.sleep(for: patience)
                guard let self, attempt == self.attempt, case let .starting(continuation) = state else { return }
                halt()
                continuation.resume(throwing: Failure.silent)
            }
        }
    }

    /// Closes the microphone, and returns once the page has handed over
    /// everything it heard up to this moment.
    func stop() async {
        attempt += 1
        let attempt = attempt
        switch state {
        case .idle, .stopping:
            return
        case let .starting(continuation):
            halt()
            continuation.resume(throwing: CancellationError())
        case .live:
            heartbeat?.cancel()
            await withCheckedContinuation { continuation in
                state = .stopping(continuation)
                run("finish()")
                Task { [weak self] in
                    try? await Task.sleep(for: Self.lastSound)
                    guard let self, attempt == self.attempt, case let .stopping(continuation) = state else { return }
                    halt()
                    continuation.resume()
                }
            }
        }
    }

    private func open() {
        #if DEBUG
        if let replay {
            run("replay('\(replay.base64EncodedString())')")
            return
        }
        #endif
        run("start()")
    }

    /// Stops the page at once, whatever it was doing.
    private func halt() {
        heartbeat?.cancel()
        startsWhenLoaded = false
        state = .idle
        run("halt()")
    }

    /// Tells the page, once a second, that the keyboard is still there. A
    /// page that hears nothing from it for three seconds closes the microphone.
    private func beat() {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                run("beat()")
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func run(_ script: String) {
        // The answer is ignored: the page says what happened in a message.
        view?.evaluateJavaScript("\(script); null") { _, _ in }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        if let encoded = body["sound"] as? String, let rate = body["rate"] as? Double {
            if case let .starting(continuation) = state {
                state = .live
                beat()
                continuation.resume()
            }
            guard case .idle = state else {
                if let samples = Self.samples(encoded) { onSound?(samples, rate) }
                return
            }
        } else if let reason = body["failed"] as? String {
            guard case let .starting(continuation) = state else { return }
            halt()
            continuation.resume(throwing: Failure.refused(reason))
        } else if body["ended"] != nil {
            ended()
        }
    }

    /// The page closed the microphone itself.
    private func ended() {
        heartbeat?.cancel()
        let was = state
        state = .idle
        switch was {
        case .idle: break
        case let .starting(continuation): continuation.resume(throwing: Failure.silent)
        case .live: onEnd?()
        case let .stopping(continuation): continuation.resume()
        }
    }

    /// The page sends its samples as the bytes of 32-bit floats, in base 64.
    static func samples(_ encoded: String) -> [Float]? {
        guard let data = Data(base64Encoded: encoded), !data.isEmpty,
              data.count.isMultiple(of: MemoryLayout<Float>.size) else { return nil }
        let count = data.count / MemoryLayout<Float>.size
        return [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            _ = data.copyBytes(to: buffer)
            initialized = count
        }
    }
}

/// Passes the page's messages on without keeping the microphone alive: a web
/// view holds on to whatever listens to it.
private final class Ear: NSObject, WKScriptMessageHandler {
    weak var microphone: WebMicrophone?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        microphone?.receive(message)
    }
}

extension WebMicrophone: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The page below, once. Nothing else is ever opened.
        !isLoaded && navigationAction.request.url == Self.address ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        guard startsWhenLoaded else { return }
        startsWhenLoaded = false
        open()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The system ended the page. Whoever was listening is told, and the
        // page is put back for the next take.
        ended()
        isLoaded = false
        webView.loadHTMLString(Self.page, baseURL: Self.address)
    }
}

extension WebMicrophone: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        type == .microphone && frame.isMainFrame && origin.host == Self.address.host() ? .grant : .deny
    }
}

extension WebMicrophone {
    /// The whole page. It draws nothing and loads nothing.
    ///
    /// `start()` opens the microphone and sends each 4,096 samples it hears.
    /// `finish()` sends the stretch being heard at that moment and then closes,
    /// so the end of the last word is not cut off. `halt()` closes at once.
    /// The page also closes by itself when the keyboard stops saying it is
    /// there (`beat()`), when the system ends the microphone, and when the
    /// page is put away.
    private static let page = """
    <!doctype html>
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
    <script>
    'use strict';
    let context = null, stream = null, source = null, node = null;
    let watch = 0, lastBeat = 0, lastSound = 0, closing = false, attempt = 0;
    const say = (message) => window.webkit.messageHandlers.\(channel).postMessage(message);

    function encode(samples) {
      const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength);
      let text = '';
      for (let at = 0; at < bytes.length; at += 8192) {
        text += String.fromCharCode.apply(null, bytes.subarray(at, at + 8192));
      }
      return btoa(text);
    }

    function halt() {
      attempt += 1;
      clearInterval(watch);
      watch = 0;
      lastSound = 0;
      closing = false;
      if (node) { node.onaudioprocess = null; node.disconnect(); node = null; }
      if (source) { source.disconnect(); source = null; }
      if (stream) { stream.getTracks().forEach((track) => track.stop()); stream = null; }
      if (context) { context.onstatechange = null; context.close(); context = null; }
    }

    function end() {
      if (!context) return;
      halt();
      say({ended: true});
    }

    function listen(input) {
      source = input;
      node = context.createScriptProcessor(4096, 1, 1);
      node.onaudioprocess = (event) => {
        lastSound = performance.now();
        say({rate: context.sampleRate, sound: encode(event.inputBuffer.getChannelData(0))});
        if (closing) end();
      };
      const quiet = context.createGain();
      quiet.gain.value = 0;
      source.connect(node);
      node.connect(quiet);
      quiet.connect(context.destination);
      lastBeat = lastSound = performance.now();
      context.onstatechange = () => {
        if (context && context.state !== 'running') end();
      };
      watch = setInterval(() => {
        const now = performance.now();
        if (now - lastBeat > 3000 || now - lastSound > 2000) end();
      }, 500);
    }

    function failed(error) {
      halt();
      say({failed: String((error && error.name) || error)});
    }

    async function start() {
      if (context) return;
      const mine = ++attempt;
      try {
        if (navigator.audioSession) navigator.audioSession.type = 'play-and-record';
        const heard = await navigator.mediaDevices.getUserMedia({audio: true});
        if (mine !== attempt) { heard.getTracks().forEach((track) => track.stop()); return; }
        stream = heard;
        stream.getAudioTracks()[0].onended = end;
        context = new AudioContext();
        await context.resume();
        if (mine !== attempt) return;
        listen(context.createMediaStreamSource(stream));
      } catch (error) {
        if (mine === attempt) failed(error);
      }
    }

    function finish() {
      if (context) closing = true; else say({ended: true});
    }

    function beat() { lastBeat = performance.now(); }

    addEventListener('pagehide', halt);
    \(replayScript)
    </script>
    """

    #if DEBUG
    /// Plays a recording through the same path the microphone's sound takes.
    private static let replayScript = """
    async function replay(encoded) {
      if (context) return;
      const mine = ++attempt;
      try {
        const text = atob(encoded);
        const bytes = new Uint8Array(text.length);
        for (let at = 0; at < text.length; at++) bytes[at] = text.charCodeAt(at);
        const player = new AudioContext();
        const sound = await player.decodeAudioData(bytes.buffer);
        if (mine !== attempt) { player.close(); return; }
        context = player;
        await context.resume();
        if (mine !== attempt) return;
        const recording = context.createBufferSource();
        recording.buffer = sound;
        recording.onended = () => { closing = true; };
        listen(recording);
        recording.start();
      } catch (error) {
        if (mine === attempt) failed(error);
      }
    }
    """
    #else
    private static let replayScript = ""
    #endif
}
