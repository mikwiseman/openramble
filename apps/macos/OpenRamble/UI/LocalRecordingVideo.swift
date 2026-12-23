import AVFoundation
import SwiftUI

/// A deliberately small AVPlayerLayer wrapper. The library owns transport
/// controls; putting another control bar inside the movie makes the same play
/// action mean two different things and exposes no useful extra capability.
struct LocalRecordingVideo: NSViewRepresentable {
    let player: AVPlayer
    /// Where the film stands. A recording that a search found opens at its
    /// words and not at its start.
    let place: @MainActor () -> TimeInterval

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        view.player = player
        view.primeFirstFrame(at: place)
    }
}

final class PlayerLayerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    var player: AVPlayer? {
        didSet {
            guard oldValue !== player else { return }
            didPrimeFirstFrame = false
            playerLayer.player = player
        }
    }

    private var didPrimeFirstFrame = false

    /// AVPlayerLayer stays black until it receives a decoded sample. The
    /// player is often loaded just before SwiftUI attaches this view, so the
    /// controller's initial seek can happen too early. Repeat that harmless
    /// seek to the same place after the layer has a real output attached. A
    /// film that plays already has its picture.
    func primeFirstFrame(at place: @escaping @MainActor () -> TimeInterval) {
        guard !didPrimeFirstFrame, let player else { return }
        didPrimeFirstFrame = true
        DispatchQueue.main.async {
            Task { @MainActor in
                guard player.rate == 0 else { return }
                let time = CMTime(seconds: place(), preferredTimescale: 600)
                _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private var playerLayer: AVPlayerLayer {
        if let layer = layer as? AVPlayerLayer { return layer }
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        self.layer = layer
        return layer
    }

    override func layout() {
        super.layout()
        layer?.frame = bounds
    }
}
