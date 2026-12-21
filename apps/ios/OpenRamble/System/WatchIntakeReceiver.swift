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

    /// Copies an incoming WatchConnectivity file synchronously into temporary
    /// storage before `WCSessionDelegate` returns and reclaims the source URL.
    nonisolated func stageTemporaryCopy(
        from sourceURL: URL,
        metadata: WatchTransferMetadata,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL? {
        let ext = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
        let staged = temporaryDirectory
            .appending(path: "watch-\(metadata.clipID.uuidString).\(ext)")
        do {
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.copyItem(at: sourceURL, to: staged)
            return staged
        } catch {
            return nil
        }
    }

    /// Delivers a staged temporary copy to `onClip` and always removes the
    /// temporary file afterward so clips never accumulate on device.
    func deliverStagedClip(at stagedURL: URL, metadata: WatchTransferMetadata) async {
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        await onClip?(stagedURL, metadata)
    }

    /// Runs the full stage -> deliver -> cleanup lifecycle for an incoming watch clip.
    @discardableResult
    func ingestReceivedFile(
        at sourceURL: URL,
        metadata: WatchTransferMetadata,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) async -> URL? {
        guard let staged = stageTemporaryCopy(
            from: sourceURL,
            metadata: metadata,
            temporaryDirectory: temporaryDirectory
        ) else {
            return nil
        }
        await deliverStagedClip(at: staged, metadata: metadata)
        return staged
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
        guard let staged = stageTemporaryCopy(from: file.fileURL, metadata: metadata) else {
            return
        }
        Task { @MainActor in
            await self.deliverStagedClip(at: staged, metadata: metadata)
        }
    }
}
#endif
