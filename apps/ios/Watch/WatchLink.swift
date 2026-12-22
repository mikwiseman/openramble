import Foundation
import WatchConnectivity

/// The way to the iPhone. The system carries the files, also when the iPhone
/// is away for a day or the watch was restarted.
@MainActor
final class WatchLink: NSObject {
    var onAnswer: ((WatchAnswer) -> Void)?
    /// The way is open, now or again.
    var onReady: (() -> Void)?

    /// Carried over and not answered yet, and when. The iPhone answers within
    /// a minute. One that never does, because it had no space or was restarted,
    /// gets the clip again, and it knows a clip by its id.
    private var delivered: [UUID: Date] = [:]
    private static let patience: TimeInterval = 5 * 60

    var isNear: Bool { WCSession.default.activationState == .activated && WCSession.default.isReachable }

    func open() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ clips: [WatchClip], from shelf: WatchShelf) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let under = Set(session.outstandingFileTransfers.compactMap { WatchClip(metadata: $0.file.metadata)?.id })
        for clip in clips where !under.contains(clip.id)
            && Date.now.timeIntervalSince(delivered[clip.id] ?? .distantPast) > Self.patience {
            #if targetEnvironment(simulator)
            // The Simulator carries messages, but no files and no user info.
            guard let sound = FileManager.default.contents(atPath: shelf.url(of: clip).path) else { continue }
            delivered[clip.id] = .now
            session.sendMessage(["name": clip.fileName, "sound": sound], replyHandler: nil)
            #else
            session.transferFile(shelf.url(of: clip), metadata: clip.metadata)
            #endif
        }
    }

    /// Everything that waited for this app in the background has been read.
    func hasNothingMore() async {
        for _ in 0 ..< 50 where WCSession.default.activationState != .activated || WCSession.default.hasContentPending {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_: WCSession, activationDidCompleteWith _: WCSessionActivationState, error _: (any Error)?) {
        Task { @MainActor in self.onReady?() }
    }

    nonisolated func sessionReachabilityDidChange(_: WCSession) {
        Task { @MainActor in self.onReady?() }
    }

    nonisolated func session(_: WCSession, didFinish transfer: WCSessionFileTransfer, error: (any Error)?) {
        guard let id = WatchClip(metadata: transfer.file.metadata)?.id else { return }
        let arrived = error == nil
        Task { @MainActor in
            if arrived { self.delivered[id] = .now }
        }
    }

    #if targetEnvironment(simulator)
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        self.session(session, didReceiveUserInfo: message)
    }
    #endif

    nonisolated func session(_: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let answer = WatchAnswer(userInfo: userInfo) else { return }
        Task { @MainActor in self.onAnswer?(answer) }
    }
}
