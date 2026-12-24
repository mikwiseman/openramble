import Combine
import DictationCore
import IOSurface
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
    nonisolated static let small = CGSize(width: 72, height: 28)

    let motion: ReedMotion
    let phase: ReedField.Phase
    var ink = Bauspiel.Palette.ink
    /// Points left free at either side, where a bent reed reaches.
    var sides = 0.0
    /// Below 1 the same field is seen from further away.
    var zoom = 1.0
    /// How dark the lines of writing are.
    var written = 0.1
    /// How loud the microphone is now, 0 to 1.
    let level: @MainActor () -> Double

    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in
            FieldSurface(
                ink: ink, sky: motion.sky, sides: sides, zoom: zoom, sun: motion.hasSun ? Bauspiel.Palette.live : nil
            ) {
                motion.turn(to: phase)
                return motion.pace(still: still).picturesPerSecond
            } picture: { width, height, time in
                if phase == .listening { motion.level = level() }
                motion.written = written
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
///
/// A field that moves is painted beside the main thread, and one that stands on
/// it, so that a page never appears without its field.
struct FieldSurface: FieldRepresentable {
    let ink: Color
    /// The part of the field's height left free above it.
    var sky = 0.0
    /// Points left free at either side, where a bent reed reaches.
    var sides = 0.0
    /// How large a point of the drawing is, in points of the page.
    var zoom = 1.0
    /// The sun is the recording light, so only a page that records has one, and
    /// the picture of a year, on its best day.
    var sun: Color?
    /// Its first picture fades in. The layer does that: an animation of SwiftUI
    /// lays out the whole row of a list for each of its steps.
    var fadesIn = false
    /// Pictures a second that are needed now, none while nothing moves.
    let rate: @MainActor () -> Int
    /// The field as it is at a moment.
    let picture: @MainActor (_ width: Double, _ height: Double, _ time: TimeInterval) -> (any ReedDrawing)?

    private func show(on surface: FieldLayer, in environment: EnvironmentValues) {
        surface.sky = sky
        surface.sides = sides
        surface.zoom = zoom
        surface.fadesIn = fadesIn
        surface.rate = rate
        surface.picture = picture
        surface.isMirrored = environment.layoutDirection == .rightToLeft
        surface.paint = ReedField.Paint(
            ink: ink.resolve(in: environment).cgColor,
            sun: sun?.resolve(in: environment).cgColor,
            sunHigh: sun == nil ? nil : Bauspiel.Brand.dot.resolve(in: environment).cgColor
        )
        surface.changed()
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
    fileprivate var zoom = 1.0
    fileprivate var fadesIn = false
    /// Writing begins where the reader's lines do, and so does the wind.
    fileprivate var isMirrored = false
    fileprivate var rate: @MainActor () -> Int = { 0 }
    fileprivate var picture: @MainActor (Double, Double, TimeInterval) -> (any ReedDrawing)? = { _, _, _ in nil }
    /// Runs for as long as something moves.
    private var clock: CADisplayLink?

    private let easel = Easel()
    /// The picture that is seen, and the last one that was asked for.
    private var shown: Easel.Picture?
    private var asked = 0
    private var isPainting = false
    /// Seconds of a processor that one picture has needed lately.
    private var cost = 0.0

    fileprivate init() {
        super.init(frame: .zero)
        #if canImport(UIKit)
        isOpaque = false
        #else
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FieldLayer is made in code") }

    /// The page around the field was composed again. While the clock runs, the
    /// next picture has whatever is new, and an additional one would only cost.
    fileprivate func changed() {
        if clock == nil { redraw() }
    }

    /// Another picture, and more after it for as long as something moves.
    @objc fileprivate func redraw() {
        let pictures = isSeen ? rate() : 0
        guard pictures > 0 else {
            clock?.invalidate()
            clock = nil
            presentSoon()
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
        let wanted = Float(ReedMotion.affordable(pictures, at: cost))
        if clock?.preferredFrameRateRange.preferred != wanted {
            clock?.preferredFrameRateRange = CAFrameRateRange(minimum: min(wanted, 30), maximum: wanted, preferred: wanted)
        }
        paintNext()
    }

    /// The next picture of a field that moves. A processor that is still busy
    /// with the last one leaves this one out: the reeds go by the time and not
    /// by the picture, so they are as fast as ever.
    private func paintNext() {
        guard !isPainting, let sketch = sketch() else { return }
        isPainting = true
        easel.paint(sketch) { [weak self] picture in
            guard let self else { return }
            isPainting = false
            // Meanwhile one may have been painted at once, and it is newer.
            guard let picture, picture.number > shown?.number ?? 0 else { return }
            shown = picture
            cost += (picture.seconds - cost) * (cost == 0 ? 1 : 0.1)
            presentSoon()
        }
    }

    /// Puts the picture on the layer. One that stands, and the first of all, is
    /// painted here and now. While a window is resized a field that moves shows
    /// its last picture stretched, for as long as the next one takes.
    private func present(on layer: CALayer?) {
        let isFirst = layer?.contents == nil
        if clock == nil || shown == nil {
            shown = sketch().flatMap { easel.paint($0) }
            if clock == nil { easel.rest() }
        }
        layer?.contents = shown?.surface
        if fadesIn, isFirst, shown != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.2
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "arrival")
        }
    }

    private func sketch() -> Easel.Sketch? {
        let height = bounds.height / (1 + sky)
        guard var paint, let size = pixels,
              let drawing = picture((bounds.width - sides * 2) / zoom, height / zoom, CACurrentMediaTime())
        else { return nil }
        paint.isAlone = true
        asked += 1
        return Easel.Sketch(
            number: asked, drawing: drawing, paint: paint, size: size, scale: scale * zoom,
            field: CGPoint(x: (isMirrored ? bounds.width - sides : sides) / zoom, y: (bounds.height - height) / zoom),
            isMirrored: isMirrored
        )
    }

    private var pixels: Easel.Size? {
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        return width > 0 && height > 0 ? Easel.Size(width: width, height: height) : nil
    }

    #if canImport(UIKit)
    private var isSeen: Bool { window != nil }
    private var scale: CGFloat { max(1, traitCollection.displayScale) }

    private func presentSoon() { setNeedsLayout() }

    override func layoutSubviews() {
        super.layoutSubviews()
        present(on: layer)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        redraw()
    }
    #else
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A recording goes on for an hour behind other windows: nothing is drawn
    /// there.
    private var isSeen: Bool { window?.occlusionState.contains(.visible) ?? false }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private var covering: AnyCancellable?

    private func presentSoon() { needsDisplay = true }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { present(on: layer) }

    /// Only for a picture that is taken of the view.
    override func draw(_ dirtyRect: NSRect) {
        guard let canvas = NSGraphicsContext.current?.cgContext else { return }
        var sketch = sketch()
        sketch?.paint.isAlone = false
        canvas.saveGState()
        canvas.scaleBy(x: zoom, y: zoom)
        sketch?.draw(in: canvas)
        canvas.restoreGState()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        covering = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in self?.redraw() }
        }
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
    #endif
}

/// Where the pictures of one field are painted, one after the other. Filling a
/// whole page with reeds takes an old processor longer than there is between two
/// pictures, and on the main thread nothing else would answer meanwhile.
private final class Easel: @unchecked Sendable {
    /// In pixels.
    struct Size: Equatable { let width, height: Int }

    /// One picture to paint, with the place of the field on it in points of the
    /// drawing. `scale` is how many pixels one of them is.
    struct Sketch: @unchecked Sendable {
        let number: Int
        let drawing: any ReedDrawing
        var paint: ReedField.Paint
        let size: Size
        let scale: CGFloat
        let field: CGPoint
        let isMirrored: Bool

        /// Into a context whose origin is the top left corner of the picture.
        func draw(in canvas: CGContext) {
            canvas.saveGState()
            canvas.translateBy(x: field.x, y: field.y)
            if isMirrored { canvas.scaleBy(x: -1, y: 1) }
            drawing.draw(in: canvas, paint: paint)
            canvas.restoreGState()
        }
    }

    struct Picture: @unchecked Sendable {
        let number: Int
        let size: Size
        let surface: IOSurface
        let seconds: TimeInterval
    }

    private let painter = ReedPainter()
    private static let colours = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let queue = DispatchQueue(label: "reeds", qos: .userInteractive)
    /// The last one painted stands at the end. One is seen, one may be on its way
    /// to the screen, and the third is free.
    private var surfaces: [IOSurface] = []

    /// One that is seen at once, so it never waits for the screen to let go of
    /// a surface.
    func paint(_ sketch: Sketch) -> Picture? { queue.sync { painted(sketch, isNeeded: true) } }

    func paint(_ sketch: Sketch, then show: @escaping @MainActor @Sendable (Picture?) -> Void) {
        queue.async { [self] in
            let picture = painted(sketch, isNeeded: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { show(picture) } }
        }
    }

    /// A field that stands needs one surface, and a list has many such fields.
    func rest() { queue.async { [self] in surfaces = surfaces.suffix(1) } }

    private func painted(_ sketch: Sketch, isNeeded: Bool) -> Picture? {
        let start = CACurrentMediaTime()
        guard let surface = free(sketch.size, isNeeded: isNeeded) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        if let field = sketch.drawing as? ReedField {
            painter.paint(
                field,
                on: ReedPainter.Sheet(
                    surface.baseAddress, width: sketch.size.width, height: sketch.size.height, bytesPerRow: surface.bytesPerRow
                ),
                at: ReedPainter.Place(x: sketch.field.x, y: sketch.field.y, scale: sketch.scale, isMirrored: sketch.isMirrored),
                in: ReedPainter.Colours(sketch.paint)
            )
        } else {
            draw(sketch, on: surface)
        }
        surfaces.append(surface)
        return Picture(
            number: sketch.number, size: sketch.size, surface: surface, seconds: CACurrentMediaTime() - start
        )
    }

    /// What is small, or stands.
    private func draw(_ sketch: Sketch, on surface: IOSurface) {
        guard let canvas = CGContext(
            data: surface.baseAddress, width: sketch.size.width, height: sketch.size.height,
            bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: Self.colours,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        canvas.clear(CGRect(x: 0, y: 0, width: sketch.size.width, height: sketch.size.height))
        canvas.translateBy(x: 0, y: CGFloat(sketch.size.height))
        canvas.scaleBy(x: sketch.scale, y: -sketch.scale)
        sketch.draw(in: canvas)
        canvas.flush()
    }

    /// Takes out the surface that was painted longest ago, once the screen has
    /// let go of it. A picture that `isNeeded` gets one more when it has not.
    private func free(_ size: Size, isNeeded: Bool) -> IOSurface? {
        surfaces.removeAll { $0.width != size.width || $0.height != size.height }
        if surfaces.count >= 3 {
            if let index = surfaces.dropLast().firstIndex(where: { !$0.isInUse }) { return surfaces.remove(at: index) }
            guard isNeeded else { return nil }
        }
        let surface = IOSurface(properties: [
            .width: size.width, .height: size.height, .bytesPerElement: 4,
            .pixelFormat: UInt32(0x4247_5241), // BGRA
        ])
        surface?.setAttachment(CGColorSpace.sRGB as String, forKey: kIOSurfaceColorSpace as String)
        return surface
    }
}
