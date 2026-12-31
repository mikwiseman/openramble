import Foundation
import WatchConnectivity

/// Takes in what was dictated on the watch, and answers it.
///
/// The watch deletes its copy only after `kept`, and `kept` is said only when
/// the sound and the list of dictations are on this iPhone's disk. Everything
/// that goes wrong before that costs nothing: the watch sends it again.
@MainActor
final class WatchInbox: NSObject {
    static let shared = WatchInbox()
    static let keptKey = "watch.kept"
    nonisolated static let soundPrefix = "watch-"

    /// Says something to the watch. The system delivers it later when the
    /// watch is away.
    private let say: @MainActor (WatchAnswer) -> Void
    private let defaults: UserDefaults
    private var dictation: Dictation?
    /// Being saved right now: the same clip can arrive twice.
    private var arriving: Set<UUID> = []

    init(defaults: UserDefaults = .standard, say: @escaping @MainActor (WatchAnswer) -> Void = WatchInbox.send) {
        self.defaults = defaults
        self.say = say
    }

    func open(for dictation: Dictation) {
        self.dictation = dictation
        dictation.onWatchWords = { [weak self] take in
            self?.say(take.hasWords ? .words(take.id, take.shapedText ?? take.text)
                : take.leftOutByLock && take.isVoiceRefused != false ? .notYourVoice(take.id) : .noWords(take.id))
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// `file` is this app's own copy, and it is gone afterwards.
    func receive(_ clip: WatchClip, at file: URL) async {
        defer { try? FileManager.default.removeItem(at: file) }
        guard let dictation, !arriving.contains(clip.id) else { return }
        // Sent again, because the answer had not arrived yet. The person may
        // have deleted the dictation meanwhile, so it must not come back.
        if kept.contains(clip.id.uuidString) { return say(.kept(clip.id, writing: false)) }
        arriving.insert(clip.id)
        defer { arriving.remove(clip.id) }
        guard await dictation.keep(clip, at: file) else { return }
        kept = kept.suffix(199) + [clip.id.uuidString]
        say(.kept(clip.id, writing: dictation.isModelOpen))
        // Without the model the words follow when the app has opened it.
        guard dictation.isModelOpen else { return }
        await dictation.write(clip.id, copies: false)
        // It stopped before the end, or the words could not be saved: the
        // watch must not say "Writing" forever.
        if let take = dictation.store.take(clip.id),
           (take.state != .written && take.state != .silent) || dictation.store.saveFailure != nil {
            say(.kept(clip.id, writing: false))
        }
    }

    private var kept: [String] {
        get { defaults.stringArray(forKey: Self.keptKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.keptKey) }
    }

    private static func send(_ answer: WatchAnswer) {
        guard WCSession.default.activationState == .activated else { return }
        #if targetEnvironment(simulator)
        WCSession.default.sendMessage(answer.userInfo, replyHandler: nil)
        #else
        WCSession.default.transferUserInfo(answer.userInfo)
        #endif
    }
}

extension WatchInbox: WCSessionDelegate {
    private nonisolated static func place(for clip: WatchClip) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(soundPrefix)\(UUID().uuidString)-\(clip.fileName)")
    }

    nonisolated func session(_: WCSession, activationDidCompleteWith _: WCSessionActivationState, error _: (any Error)?) {}
    nonisolated func sessionDidBecomeInactive(_: WCSession) {}
    /// Another watch is on the wrist now.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    #if targetEnvironment(simulator)
    /// The Simulator carries messages, but no files.
    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        guard let clip = WatchClip(metadata: message), let sound = message["sound"] as? Data else { return }
        let file = Self.place(for: clip)
        do { try sound.write(to: file) } catch { return }
        Task { @MainActor in await self.receive(clip, at: file) }
    }
    #endif

    nonisolated func session(_: WCSession, didReceive received: WCSessionFile) {
        guard let clip = WatchClip(metadata: received.metadata) else { return }
        // The system deletes its file when this returns.
        let file = Self.place(for: clip)
        do { try FileManager.default.moveItem(at: received.fileURL, to: file) } catch { return }
        Task { @MainActor in await self.receive(clip, at: file) }
    }
}
