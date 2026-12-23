import Combine
import DictationCore
import QuartzCore
import SwiftUI

/// The recording, drawn: a field of reeds with your voice as the wind. The same
/// view on Mac and iPhone; what it draws and when it moves is in DictationCore,
/// and the rules are in `design/motion/README.md`.
///
/// Red is the recording light, so whoever shows it in the small size passes red
/// only while a microphone is open. It asks for the loudness once for every
/// picture, so a voice never makes the page around the reeds compose itself
/// again. It says nothing to a screen reader: the words beside it do.
struct ReedsView: View {
    /// The field in the capsule and beside a name.
    static let small = CGSize(width: 72, height: 28)

    let motion: ReedMotion
    let phase: ReedField.Phase
    var ink = Bauspiel.Palette.ink
    /// How loud the microphone is now, 0 to 1.
    let level: @MainActor () -> Double

    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in
            FieldSurface(ink: ink, sky: motion.sky, sun: motion.hasSun ? Bauspiel.Palette.live : nil) {
                motion.turn(to: phase)
                return motion.pace(still: still).picturesPerSecond
            } picture: { width, height, time in
                if phase == .listening { motion.level = level() }
                motion.move(width: width, height: height, at: time, still: still)
                return motion.field
            }
            // The glow of a loud voice reaches over the field.
            .frame(height: place.size.height * (1 + motion.sky))
            .frame(height: place.size.height, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The field of the first page. No microphone is open, so it has no sun and
/// only a light breeze, and a hand that moves over the reeds strokes them.
struct QuietReeds: View {
    @State private var motion = ReedMotion(size: .stage, hears: false)
    /// Where the hand is. A new place is a new picture.
    @State private var hand: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        FieldSurface(ink: Bauspiel.Palette.ink) {
            motion.turn(to: .listening)
            return motion.pace(still: still).picturesPerSecond
        } picture: { [hand] width, height, time in
            _ = hand
            motion.move(width: width, height: height, at: time, still: still)
            return motion.field
        }
        .contentShape(.rect)
        .modifier(Strokes { stroke in
            if let stroke, !still { motion.brush(at: stroke.x, speed: stroke.speed) }
            hand = stroke?.x
        })
        .accessibilityHidden(true)
    }
}

/// A finger or a pointer that moves over reeds, as a hand in the grass.
struct Strokes: ViewModifier {
    struct Stroke {
        /// Points from the side where writing begins.
        let x: CGFloat
        /// Points a second.
        let speed: Double
    }

    /// The hand at a new place, and `nil` when it is gone.
    let act: (Stroke?) -> Void

    @State private var width: CGFloat = 0
    @State private var last: (x: CGFloat, time: TimeInterval)?
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            #if os(macOS)
            .onContinuousHover { hover in
                if case let .active(place) = hover { move(to: place.x) } else { leave() }
            }
            #else
            // The page under it can still be scrolled.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { move(to: $0.location.x) }
                    .onEnded { _ in leave() }
            )
            #endif
    }

    private func move(to place: CGFloat) {
        guard width > 0 else { return }
        let x = min(max(0, direction == .rightToLeft ? width - place : place), width)
        let now = ProcessInfo.processInfo.systemUptime
        act(Stroke(x: x, speed: last.map { Double(x - $0.x) / max(0.008, now - $0.time) } ?? 0))
        last = (x, now)
    }

    private func leave() {
        last = nil
        act(nil)
    }
}

#if canImport(UIKit)
typealias FieldPlatformView = UIView
typealias FieldRepresentable = UIViewRepresentable
#else
typealias FieldPlatformView = NSView
typealias FieldRepresentable = NSViewRepresentable
#endif

/// Something drawn with reeds: the field, the line of a dictation, the page of
/// a year.
protocol ReedDrawing {
    /// Paints it into a context whose origin is the top left corner.
    func draw(in context: CGContext, paint: ReedField.Paint)
}

extension ReedField: ReedDrawing {}

/// How much of a drawing has grown, 0 to 1. It grows once, and then stands.
@MainActor
final class Growth {
    private var start: TimeInterval?
    private(set) var isDone = false

    func amount(at time: TimeInterval, seconds: Double) -> Double {
        guard !isDone else { return 1 }
        let begun = start ?? time
        start = begun
        isDone = time - begun >= seconds
        return isDone ? 1 : (time - begun) / seconds
    }

    func finish() { isDone = true }
}

/// A field on a layer that draws itself in step with the display. In SwiftUI's
/// own canvas every picture went through the whole page, which cost the capsule
/// more than a processor core.
struct FieldSurface: FieldRepresentable {
    let ink: Color
    /// The part of the field's height left free above it.
    var sky = 0.0
    /// Points left free at either side, where a bent reed reaches.
    var sides = 0.0
    /// The sun is the recording light, so only a page that records has one, and
    /// the picture of a year, on its best day.
    var sun: Color?
    /// Pictures a second that are needed now, none while nothing moves.
    let rate: @MainActor () -> Int
    /// The field as it is at a moment.
    let picture: @MainActor (_ width: Double, _ height: Double, _ time: TimeInterval) -> (any ReedDrawing)?

    private func show(on surface: FieldLayer, in environment: EnvironmentValues) {
        surface.sky = sky
        surface.sides = sides
        surface.rate = rate
        surface.picture = picture
        surface.isMirrored = environment.layoutDirection == .rightToLeft
        surface.paint = ReedField.Paint(
            ink: ink.resolve(in: environment).cgColor,
            sun: sun?.resolve(in: environment).cgColor,
            sunHigh: sun == nil ? nil : Bauspiel.Brand.dot.resolve(in: environment).cgColor
        )
        surface.redraw()
    }

    #if canImport(UIKit)
    func makeUIView(context: Context) -> FieldLayer { FieldLayer() }
    func updateUIView(_ surface: FieldLayer, context: Context) { show(on: surface, in: context.environment) }
    #else
    func makeNSView(context: Context) -> FieldLayer { FieldLayer() }
    func updateNSView(_ surface: FieldLayer, context: Context) { show(on: surface, in: context.environment) }
    #endif
}

final class FieldLayer: FieldPlatformView {
    fileprivate var paint: ReedField.Paint?
    fileprivate var sky = 0.0
    fileprivate var sides = 0.0
    /// Writing begins where the reader's lines do, and so does the wind.
    fileprivate var isMirrored = false
    fileprivate var rate: @MainActor () -> Int = { 0 }
    fileprivate var picture: @MainActor (Double, Double, TimeInterval) -> (any ReedDrawing)? = { _, _, _ in nil }
    private var clock: CADisplayLink?

    fileprivate init() {
        super.init(frame: .zero)
        #if canImport(UIKit)
        isOpaque = false
        contentMode = .redraw
        #else
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FieldLayer is made in code") }

    /// Another picture, and more after it for as long as something moves.
    @objc fileprivate func redraw() {
        #if canImport(UIKit)
        setNeedsDisplay()
        #else
        needsDisplay = true
        #endif

        let pictures = isSeen ? rate() : 0
        guard pictures > 0 else {
            clock?.invalidate()
            clock = nil
            return
        }
        if clock == nil {
            #if canImport(UIKit)
            clock = CADisplayLink(target: self, selector: #selector(redraw))
            #else
            clock = displayLink(target: self, selector: #selector(redraw))
            #endif
            clock?.add(to: .main, forMode: .common)
        }
        let wanted = Float(pictures)
        if clock?.preferredFrameRateRange.preferred != wanted {
            clock?.preferredFrameRateRange = CAFrameRateRange(minimum: min(wanted, 30), maximum: wanted, preferred: wanted)
        }
    }

    #if canImport(UIKit)
    private var isSeen: Bool { window != nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        redraw()
    }

    override func draw(_ rect: CGRect) {
        if let canvas = UIGraphicsGetCurrentContext() { paint(on: canvas) }
    }
    #else
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A recording goes on for an hour behind other windows: nothing is drawn
    /// there.
    private var isSeen: Bool { window?.occlusionState.contains(.visible) ?? false }
    private var covering: AnyCancellable?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        covering = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in self?.redraw() }
        }
        redraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let canvas = NSGraphicsContext.current?.cgContext { paint(on: canvas) }
    }
    #endif

    private func paint(on canvas: CGContext) {
        let height = bounds.height / (1 + sky)
        guard let paint, let field = picture(bounds.width - sides * 2, height, CACurrentMediaTime()) else { return }
        canvas.translateBy(x: isMirrored ? bounds.width - sides : sides, y: bounds.height - height)
        if isMirrored { canvas.scaleBy(x: -1, y: 1) }
        field.draw(in: canvas, paint: paint)
    }
}
