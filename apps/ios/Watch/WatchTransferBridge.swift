import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// Local Watch-to-iPhone offline file transfer queue backed by `WatchConnectivity`.
/// Holds clips durably on Watch disk until the companion iPhone confirms receipt.
/// Zero network APIs; local file I/O only via `FileManager`.
#if os(watchOS)
@MainActor
final class WatchTransferBridge: NSObject {
    var onPendingCountChanged: ((Int) -> Void)?

    let storageDirectory: URL
    private let manifestURL: URL
    private var clips: [WatchPendingClip] = []

    var pendingCount: Int { clips.count }

    override init() {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        storageDirectory = support.appending(path: "WatchClips", directoryHint: .isDirectory)
        manifestURL = storageDirectory.appending(path: "pending-clips.json")
        super.init()
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        loadManifest()
    }

    func activate() {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated {
            session.activate()
        }
        flushPending()
        #endif
    }

    func enqueue(_ clip: WatchPendingClip) {
        clips.append(clip)
        saveManifest()
        onPendingCountChanged?(clips.count)
        transfer(clip)
    }

    private func flushPending() {
        for clip in clips {
            transfer(clip)
        }
    }

    private func transfer(_ clip: WatchPendingClip) {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let fileURL = storageDirectory.appending(path: clip.fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            remove(clipID: clip.id)
            return
        }
        let metadata: [String: Any] = [
            "clipID": clip.id.uuidString,
            "recordedAt": clip.recordedAt.timeIntervalSince1970,
            "durationSeconds": clip.durationSeconds,
            "flaggedOffsets": clip.flaggedOffsets,
        ]
        WCSession.default.transferFile(fileURL, metadata: metadata)
        #endif
    }

    private func remove(clipID: UUID) {
        if let index = clips.firstIndex(where: { $0.id == clipID }) {
            let removed = clips.remove(at: index)
            try? FileManager.default.removeItem(at: storageDirectory.appending(path: removed.fileName))
            saveManifest()
            onPendingCountChanged?(clips.count)
        }
    }

    private func loadManifest() {
        guard let data = FileManager.default.contents(atPath: manifestURL.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        clips = (try? decoder.decode([WatchPendingClip].self, from: data)) ?? []
    }

    private func saveManifest() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(clips) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }
}

#if canImport(WatchConnectivity)
extension WatchTransferBridge: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        if activationState == .activated {
            Task { @MainActor in self.flushPending() }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didFinish fileTransfer: WCSessionFileTransfer,
        error: (any Error)?
    ) {
        guard error == nil,
              let idString = fileTransfer.file.metadata?["clipID"] as? String,
              let clipID = UUID(uuidString: idString) else { return }
        Task { @MainActor in
            self.remove(clipID: clipID)
        }
    }
}
#endif
#endif
