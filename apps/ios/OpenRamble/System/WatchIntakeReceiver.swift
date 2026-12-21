import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// Strictly local offline receiver for Apple Watch standalone AAC recordings
/// delivered over `WatchConnectivity` when the watch comes back in range.
@MainActor
final class WatchIntakeReceiver: NSObject {
    static let shared = WatchIntakeReceiver()

    private var onClip: (@MainActor (URL, WatchTransferMetadata) async -> Void)?

    func start(onClip: @escaping @MainActor (URL, WatchTransferMetadata) async -> Void) {
        self.onClip = onClip
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        }
        #endif
    }
}

#if canImport(WatchConnectivity)
extension WatchIntakeReceiver: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // WatchConnectivity deletes `file.fileURL` as soon as this callback returns;
        // copy synchronously into temporary storage before hopping to MainActor.
        let metadata = WatchTransferMetadata.from(userInfo: file.metadata)
        let ext = file.fileURL.pathExtension.isEmpty ? "m4a" : file.fileURL.pathExtension
        let staged = FileManager.default.temporaryDirectory
            .appending(path: "watch-\(metadata.clipID.uuidString).\(ext)")
        do {
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.copyItem(at: file.fileURL, to: staged)
        } catch {
            return
        }
        Task { @MainActor in
            await WatchIntakeReceiver.shared.onClip?(staged, metadata)
        }
    }
}
#endif
