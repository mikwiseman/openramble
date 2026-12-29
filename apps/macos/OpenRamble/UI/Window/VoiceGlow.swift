import AppKit
import Combine
import DictationCore
import SwiftUI

/// The red round the dot while a recording runs. It grows with every voice that is recorded, so
/// whoever speaks sees that it is heard before the words are there. It is moved on a layer of its
/// own: a voice costs a circle and not a page.
struct VoiceGlow: NSViewRepresentable {
    let isOn: Bool
    /// The highest sample of the last tenth of a second.
    let peak: @MainActor () -> Float
    @Environment(\.accessibilityReduceMotion) private var still

    func makeNSView(context: Context) -> VoiceGlowView { VoiceGlowView() }

    func updateNSView(_ view: VoiceGlowView, context: Context) {
        view.show(
            isOn: isOn, colour: Bauspiel.Brand.dot.resolve(in: context.environment).cgColor, grows: !still, peak: peak
        )
    }
}

/// Asks how loud it is for as long as sound is recorded and the window is seen.
final class VoiceGlowView: NSView {
    private let glow = CALayer()
    private var motion = GlowMotion()
    private var isOn = false
    private var grows = true
    private var peak: (@MainActor () -> Float)?
    private var clock: CADisplayLink?
    private var askedAt: CFTimeInterval = 0
    private var covering: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        glow.bounds = CGRect(x: 0, y: 0, width: GlowMotion.size, height: GlowMotion.size)
        glow.cornerRadius = GlowMotion.size / 2
        layer?.addSublayer(glow)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("VoiceGlowView is made in code") }

    func show(isOn: Bool, colour: CGColor, grows: Bool, peak: @escaping @MainActor () -> Float) {
        self.isOn = isOn
        self.grows = grows
        self.peak = peak
        paint(in: colour)
        follow()
    }

    /// Asks again for as long as there is a sound, or something of one is still to be seen.
    private func follow() {
        guard isOn || motion.shown > 0, isSeen else {
            clock?.invalidate()
            clock = nil
            return
        }
        guard clock == nil else { return }
        askedAt = CACurrentMediaTime()
        clock = displayLink(target: self, selector: #selector(ask))
        clock?.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        clock?.add(to: .main, forMode: .common)
    }

    @objc private func ask() {
        let now = CACurrentMediaTime()
        motion.hear(isOn ? peak?() ?? 0 : nil, for: now - askedAt)
        askedAt = now
        paint()
        follow()
    }

    private func paint(in colour: CGColor? = nil) {
        CATransaction.begin()
        // The motion is soft by itself.
        CATransaction.setDisableActions(true)
        if let colour { glow.backgroundColor = colour }
        glow.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let scale = motion.scale(grows: grows)
        glow.transform = CATransform3DMakeScale(scale, scale, 1)
        glow.opacity = Float(motion.opacity(grows: grows))
        CATransaction.commit()
    }

    private var isSeen: Bool { window?.occlusionState.contains(.visible) ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        covering = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in self?.follow() }
        }
        follow()
    }

    override func layout() {
        super.layout()
        paint()
    }
}
