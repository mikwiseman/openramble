import CoreGraphics
import DictationCore
import Foundation
import RambleCore
import SwiftUI

// The ones who make noise, and the small face that shows what to do. Drawn as
// lines from one hand with the signs of the app: ink on paper, round ends, two
// dots for eyes. The coordinates match `apps/desktop/ui/window/folk.js`.

/// What the small face beside the cue is doing.
enum GameFace: Equatable, Hashable, Sendable {
    case talks, smiles, sighs, hushes
}

/// 56 points high beside the words, 48 in a narrow window. `loud` opens the
/// mouth of `.talks`.
struct FaceView: View {
    private let face: GameFace
    private let loud: @MainActor () -> Double
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.self) private var environment

    init(_ face: GameFace, loud: @escaping @MainActor () -> Double) {
        self.face = face
        self.loud = loud
    }

    var body: some View {
        let size: CGFloat = shape.isNarrow ? 48 : 56
        let page = Bauspiel.Palette.sheet.resolve(in: environment).cgColor
        // On a layer of its own, as the field below it. Drawn by SwiftUI's canvas
        // on a clock, the face laid out the whole window without a pause, and went
        // on behind other windows.
        FieldSurface(ink: Bauspiel.Palette.ink) { [face, still] in
            face == .talks && !still ? 60 : 0
        } picture: { [face, still, loud, page] width, height, _ in
            FaceSketch(
                face: face, loud: face == .talks && !still ? loud() : 0, isStill: still,
                size: CGSize(width: width, height: height), page: page
            )
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The small face as it is at one moment.
private struct FaceSketch: ReedDrawing {
    let face: GameFace
    let loud: Double
    let isStill: Bool
    let size: CGSize
    let page: CGColor

    func draw(in context: CGContext, paint: ReedField.Paint) {
        GameFolk.drawFace(
            face, loud: loud, isStill: isStill,
            in: context, rect: CGRect(origin: .zero, size: size), ink: paint.ink, page: page
        )
    }
}

/// Drawings of the five noisy guests and the cue face, in their own unit box.
enum GameFolk {
    /// Line width in each drawing's own units.
    static let lineWidth: CGFloat = 4.5

    /// Back to front: the goose stands behind the smaller guests, so nobody is
    /// hidden in a narrow window.
    static let drawOrder: [FfiGuest] = [.goose, .radio, .cafe, .neighbours, .band]

    /// A guest's drawing box, where it stands across the field (0...1), and its
    /// height against the field.
    struct Spec: Equatable, Sendable {
        let box: CGSize
        let at: Double
        let high: Double
    }

    /// Live guests move their parts with sound and time; on the saved card they
    /// stand in their neutral drawing.
    enum Pose: Equatable, Sendable {
        case live(loud: Double, time: Double)
        case card
    }

    /// A turn (degrees), scale and offset of one part, seen from `(x, y)`.
    struct PartTransform: Equatable, Sendable {
        let x, y: Double
        let turn: Double
        let wide: Double
        let high: Double
        let right: Double
        let down: Double

        static let identity = PartTransform(x: 0, y: 0)

        init(
            x: Double, y: Double, turn: Double = 0,
            wide: Double = 1, high: Double? = nil, right: Double = 0, down: Double = 0
        ) {
            self.x = x
            self.y = y
            self.turn = turn
            self.wide = wide
            self.high = high ?? wide
            self.right = right
            self.down = down
        }
    }

    static func spec(for guest: FfiGuest) -> Spec {
        switch guest {
        case .radio: Spec(box: CGSize(width: 200, height: 200), at: 0.13, high: 0.44)
        case .cafe: Spec(box: CGSize(width: 200, height: 200), at: 0.31, high: 0.38)
        case .neighbours: Spec(box: CGSize(width: 260, height: 200), at: 0.7, high: 0.46)
        case .band: Spec(box: CGSize(width: 220, height: 220), at: 0.885, high: 0.54)
        case .goose: Spec(box: CGSize(width: 240, height: 320), at: 0.5, high: 0.86)
        }
    }

    /// Paints `guest` into `rect` of a top-left-origin `CGContext`.
    static func drawGuest(
        _ guest: FfiGuest, pose: Pose, isAsleep: Bool,
        in context: CGContext, rect: CGRect, ink: CGColor, page: CGColor
    ) {
        let spec = spec(for: guest)
        // On the live stage the bottom sits at `box.height`; on the card a full
        // 8-unit margin surrounds all four sides (`folk.js`).
        let extraHigh: CGFloat = pose == .card ? 16 : 8
        let viewBox = CGRect(x: -8, y: -8, width: spec.box.width + 16, height: spec.box.height + extraHigh)
        fitted(viewBox: viewBox, into: rect, in: context) {
            switch guest {
            case .radio: drawRadio(pose: pose, isAsleep: isAsleep, ink: ink, page: page, in: context)
            case .cafe: drawCafe(pose: pose, isAsleep: isAsleep, ink: ink, page: page, in: context)
            case .neighbours: drawNeighbours(pose: pose, isAsleep: isAsleep, ink: ink, page: page, in: context)
            case .band: drawBand(pose: pose, isAsleep: isAsleep, ink: ink, page: page, in: context)
            case .goose: drawGoose(pose: pose, isAsleep: isAsleep, ink: ink, page: page, in: context)
            }
        }
    }

    /// Paints the small cue `face` into `rect` of a top-left-origin `CGContext`.
    static func drawFace(
        _ face: GameFace, loud: Double, isStill: Bool,
        in context: CGContext, rect: CGRect, ink: CGColor, page: CGColor
    ) {
        let viewBox = CGRect(x: -8, y: -8, width: 136, height: 128)
        let level = min(1, max(0, loud))
        fitted(viewBox: viewBox, into: rect, in: context) {
            let hair = CGMutablePath()
            hair.move(to: CGPoint(x: 60, y: 18))
            hair.addCurve(
                to: CGPoint(x: 72, y: 4), control1: CGPoint(x: 58, y: 10), control2: CGPoint(x: 64, y: 5)
            )
            stroke(hair, color: ink, in: context)

            let head = CGPath(ellipseIn: CGRect(x: 12, y: 18, width: 96, height: 96), transform: nil)
            fillAndStroke(head, fill: page, stroke: ink, in: context)

            drawEyes([CGPoint(x: 43, y: 58), CGPoint(x: 77, y: 58)], radius: 5, isAsleep: false, ink: ink, in: context)

            switch face {
            case .talks:
                let mouth = CGPath(ellipseIn: CGRect(x: 46, y: 71, width: 28, height: 26), transform: nil)
                let part = isStill
                    ? PartTransform.identity
                    : PartTransform(x: 60, y: 84, wide: 0.7 + level * 0.4, high: 0.14 + level * 1.2)
                transformed(part, in: context) { fill(mouth, color: ink, in: context) }
            case .smiles:
                let smile = CGMutablePath()
                smile.move(to: CGPoint(x: 40, y: 78))
                smile.addQuadCurve(to: CGPoint(x: 80, y: 78), control: CGPoint(x: 60, y: 100))
                stroke(smile, color: ink, in: context)
            case .sighs:
                let sigh = CGMutablePath()
                sigh.move(to: CGPoint(x: 44, y: 88))
                sigh.addQuadCurve(to: CGPoint(x: 76, y: 88), control: CGPoint(x: 60, y: 79))
                stroke(sigh, color: ink, in: context)
            case .hushes:
                let mouth = CGMutablePath()
                mouth.move(to: CGPoint(x: 52, y: 84))
                mouth.addLine(to: CGPoint(x: 68, y: 84))
                stroke(mouth, color: ink, in: context)

                let hand = CGMutablePath()
                hand.move(to: CGPoint(x: 53, y: 118))
                hand.addLine(to: CGPoint(x: 53, y: 80))
                hand.addCurve(
                    to: CGPoint(x: 67, y: 80), control1: CGPoint(x: 53, y: 71), control2: CGPoint(x: 67, y: 71)
                )
                hand.addLine(to: CGPoint(x: 67, y: 100))
                hand.addLine(to: CGPoint(x: 79, y: 100))
                hand.addCurve(
                    to: CGPoint(x: 87, y: 118), control1: CGPoint(x: 87, y: 100), control2: CGPoint(x: 89, y: 106)
                )
                fillAndStroke(hand, fill: page, stroke: ink, in: context)
            }
        }
    }

    // MARK: - The five guests

    private static func drawRadio(pose: Pose, isAsleep: Bool, ink: CGColor, page: CGColor, in context: CGContext) {
        let antennaMove: PartTransform
        let mouthMove: PartTransform
        switch pose {
        case .card:
            antennaMove = .identity
            mouthMove = .identity
        case let .live(loud, time):
            antennaMove = PartTransform(x: 140, y: 74, turn: sin(time * 21) * 7 * loud)
            mouthMove = PartTransform(x: 100, y: 136, wide: 0.45 + loud * 1.15)
        }

        transformed(antennaMove, in: context) {
            let rod = CGMutablePath()
            rod.move(to: CGPoint(x: 140, y: 74))
            rod.addLine(to: CGPoint(x: 172, y: 20))
            stroke(rod, color: ink, in: context)

            let tip = CGPath(ellipseIn: CGRect(x: 168, y: 13, width: 10, height: 10), transform: nil)
            fillAndStroke(tip, fill: page, stroke: ink, in: context)
        }

        let handle = CGMutablePath()
        handle.move(to: CGPoint(x: 62, y: 74))
        handle.addCurve(
            to: CGPoint(x: 138, y: 74), control1: CGPoint(x: 62, y: 48), control2: CGPoint(x: 138, y: 48)
        )
        stroke(handle, color: ink, in: context)

        let feet = CGMutablePath()
        feet.move(to: CGPoint(x: 58, y: 184))
        feet.addLine(to: CGPoint(x: 58, y: 198))
        feet.move(to: CGPoint(x: 142, y: 184))
        feet.addLine(to: CGPoint(x: 142, y: 198))
        stroke(feet, color: ink, in: context)

        let body = CGPath(
            roundedRect: CGRect(x: 24, y: 74, width: 152, height: 112),
            cornerWidth: 24, cornerHeight: 24, transform: nil
        )
        fillAndStroke(body, fill: page, stroke: ink, in: context)

        drawEyes([CGPoint(x: 56, y: 104), CGPoint(x: 144, y: 104)], isAsleep: isAsleep, ink: ink, in: context)

        let ring = CGPath(ellipseIn: CGRect(x: 67, y: 103, width: 66, height: 66), transform: nil)
        stroke(ring, color: ink, in: context)

        transformed(mouthMove, in: context) {
            let mouth = CGPath(ellipseIn: CGRect(x: 85, y: 121, width: 30, height: 30), transform: nil)
            fill(mouth, color: ink, in: context)
        }

        let grille = CGMutablePath()
        for (x, y) in [(46.0, 150.0), (46.0, 162.0), (144.0, 150.0), (144.0, 162.0)] {
            grille.move(to: CGPoint(x: x, y: y))
            grille.addLine(to: CGPoint(x: x + 10, y: y))
        }
        stroke(grille, color: ink, in: context)
    }

    private static func drawCafe(pose: Pose, isAsleep: Bool, ink: CGColor, page: CGColor, in context: CGContext) {
        let steamMove: PartTransform
        let spoonMove: PartTransform
        let mouthMove: PartTransform
        switch pose {
        case .card:
            steamMove = .identity
            spoonMove = .identity
            mouthMove = .identity
        case let .live(loud, time):
            steamMove = PartTransform(
                x: 94, y: 72, wide: 1, high: 0.72 + loud * 0.4, right: sin(time * 3) * 3 * loud
            )
            spoonMove = PartTransform(x: 126, y: 96, turn: sin(time * 26) * 9 * loud)
            mouthMove = PartTransform(x: 96, y: 146, wide: 0.7 + loud * 0.3, high: 0.18 + loud * 1.1)
        }

        transformed(steamMove, in: context) {
            let steam = CGMutablePath()
            steam.move(to: CGPoint(x: 70, y: 72))
            steam.addCurve(
                to: CGPoint(x: 70, y: 40), control1: CGPoint(x: 61, y: 60), control2: CGPoint(x: 79, y: 54)
            )
            steam.move(to: CGPoint(x: 94, y: 66))
            steam.addCurve(
                to: CGPoint(x: 94, y: 30), control1: CGPoint(x: 85, y: 54), control2: CGPoint(x: 103, y: 46)
            )
            steam.move(to: CGPoint(x: 118, y: 72))
            steam.addCurve(
                to: CGPoint(x: 118, y: 40), control1: CGPoint(x: 109, y: 60), control2: CGPoint(x: 127, y: 54)
            )
            stroke(steam, color: ink, in: context)
        }

        transformed(spoonMove, in: context) {
            let stem = CGMutablePath()
            stem.move(to: CGPoint(x: 126, y: 96))
            stem.addLine(to: CGPoint(x: 158, y: 38))
            stroke(stem, color: ink, in: context)

            transformed(PartTransform(x: 163, y: 28, turn: 29), in: context) {
                let bowl = CGPath(ellipseIn: CGRect(x: 155, y: 15, width: 16, height: 26), transform: nil)
                fillAndStroke(bowl, fill: page, stroke: ink, in: context)
            }
        }

        let handle = CGMutablePath()
        handle.move(to: CGPoint(x: 144, y: 108))
        handle.addCurve(
            to: CGPoint(x: 134, y: 152), control1: CGPoint(x: 180, y: 102), control2: CGPoint(x: 178, y: 154)
        )
        stroke(handle, color: ink, in: context)

        let cup = CGMutablePath()
        cup.move(to: CGPoint(x: 42, y: 92))
        cup.addLine(to: CGPoint(x: 150, y: 92))
        cup.addCurve(
            to: CGPoint(x: 96, y: 178), control1: CGPoint(x: 150, y: 150), control2: CGPoint(x: 134, y: 178)
        )
        cup.addCurve(
            to: CGPoint(x: 42, y: 92), control1: CGPoint(x: 58, y: 178), control2: CGPoint(x: 42, y: 150)
        )
        cup.closeSubpath()
        fillAndStroke(cup, fill: page, stroke: ink, in: context)

        drawEyes([CGPoint(x: 76, y: 122), CGPoint(x: 116, y: 122)], isAsleep: isAsleep, ink: ink, in: context)

        transformed(mouthMove, in: context) {
            let mouth = CGPath(ellipseIn: CGRect(x: 86, y: 137, width: 20, height: 18), transform: nil)
            fill(mouth, color: ink, in: context)
        }

        let saucer = CGMutablePath()
        saucer.move(to: CGPoint(x: 24, y: 184))
        saucer.addQuadCurve(to: CGPoint(x: 168, y: 184), control: CGPoint(x: 96, y: 204))
        stroke(saucer, color: ink, in: context)
    }

    private static func drawNeighbours(pose: Pose, isAsleep: Bool, ink: CGColor, page: CGColor, in context: CGContext) {
        let leftMove: PartTransform
        let rightMove: PartTransform
        let mouthMove: PartTransform
        let otherMove: PartTransform
        let wordsMove: PartTransform
        switch pose {
        case .card:
            leftMove = .identity
            rightMove = .identity
            mouthMove = .identity
            otherMove = .identity
            wordsMove = .identity
        case let .live(loud, time):
            // One of them talks, then the other: nobody listens anyway.
            let turn = sin(time * 1.9) > 0
            mouthMove = PartTransform(x: 84, y: 119, wide: 0.8, high: 0.16 + (turn ? loud * 1.15 : 0))
            otherMove = PartTransform(x: 176, y: 126, wide: 0.8, high: 0.16 + (turn ? 0 : loud * 1.15))
            leftMove = PartTransform(x: 58, y: 200, turn: turn ? 5 * loud : -1.5 * loud)
            rightMove = PartTransform(x: 202, y: 200, turn: turn ? 1.5 * loud : -5 * loud)
            wordsMove = PartTransform(x: 128, y: 40, wide: min(1, loud * 1.6))
        }

        transformed(leftMove, in: context) {
            let shoulders = CGMutablePath()
            shoulders.move(to: CGPoint(x: 6, y: 200))
            shoulders.addCurve(
                to: CGPoint(x: 58, y: 142), control1: CGPoint(x: 6, y: 154), control2: CGPoint(x: 30, y: 142)
            )
            shoulders.addCurve(
                to: CGPoint(x: 108, y: 200), control1: CGPoint(x: 86, y: 142), control2: CGPoint(x: 108, y: 156)
            )
            fillAndStroke(shoulders, fill: page, stroke: ink, in: context)

            let bun = CGPath(ellipseIn: CGRect(x: 51, y: 29, width: 30, height: 30), transform: nil)
            fillAndStroke(bun, fill: page, stroke: ink, in: context)

            let head = CGPath(ellipseIn: CGRect(x: 18, y: 54, width: 88, height: 88), transform: nil)
            fillAndStroke(head, fill: page, stroke: ink, in: context)

            let hair = CGMutablePath()
            hair.move(to: CGPoint(x: 22, y: 80))
            hair.addCurve(
                to: CGPoint(x: 64, y: 56), control1: CGPoint(x: 42, y: 82), control2: CGPoint(x: 58, y: 74)
            )
            hair.addCurve(
                to: CGPoint(x: 104, y: 76), control1: CGPoint(x: 72, y: 70), control2: CGPoint(x: 86, y: 76)
            )
            stroke(hair, color: ink, in: context)

            drawEyes([CGPoint(x: 70, y: 94), CGPoint(x: 94, y: 94)], isAsleep: isAsleep, ink: ink, in: context)

            transformed(mouthMove, in: context) {
                let mouth = CGPath(ellipseIn: CGRect(x: 71, y: 107, width: 26, height: 24), transform: nil)
                fill(mouth, color: ink, in: context)
            }
        }

        transformed(rightMove, in: context) {
            let shoulders = CGMutablePath()
            shoulders.move(to: CGPoint(x: 152, y: 200))
            shoulders.addCurve(
                to: CGPoint(x: 202, y: 142), control1: CGPoint(x: 152, y: 156), control2: CGPoint(x: 176, y: 142)
            )
            shoulders.addCurve(
                to: CGPoint(x: 254, y: 200), control1: CGPoint(x: 228, y: 142), control2: CGPoint(x: 254, y: 154)
            )
            fillAndStroke(shoulders, fill: page, stroke: ink, in: context)

            let head = CGPath(ellipseIn: CGRect(x: 154, y: 54, width: 88, height: 88), transform: nil)
            fillAndStroke(head, fill: page, stroke: ink, in: context)

            let cap = CGMutablePath()
            cap.move(to: CGPoint(x: 156, y: 84))
            cap.addCurve(
                to: CGPoint(x: 130, y: 92), control1: CGPoint(x: 140, y: 84), control2: CGPoint(x: 132, y: 88)
            )
            cap.addCurve(
                to: CGPoint(x: 170, y: 90), control1: CGPoint(x: 144, y: 96), control2: CGPoint(x: 160, y: 94)
            )
            cap.addCurve(
                to: CGPoint(x: 240, y: 90), control1: CGPoint(x: 196, y: 82), control2: CGPoint(x: 220, y: 82)
            )
            cap.addCurve(
                to: CGPoint(x: 196, y: 48), control1: CGPoint(x: 238, y: 64), control2: CGPoint(x: 220, y: 48)
            )
            cap.addCurve(
                to: CGPoint(x: 156, y: 84), control1: CGPoint(x: 174, y: 48), control2: CGPoint(x: 160, y: 62)
            )
            cap.closeSubpath()
            fillAndStroke(cap, fill: page, stroke: ink, in: context)

            drawEyes([CGPoint(x: 166, y: 104), CGPoint(x: 190, y: 104)], isAsleep: isAsleep, ink: ink, in: context)

            transformed(otherMove, in: context) {
                let mouth = CGPath(ellipseIn: CGRect(x: 163, y: 115, width: 26, height: 22), transform: nil)
                fill(mouth, color: ink, in: context)
            }
        }

        transformed(wordsMove, in: context) {
            let words = CGMutablePath()
            words.move(to: CGPoint(x: 118, y: 34))
            words.addLine(to: CGPoint(x: 118, y: 16))
            words.move(to: CGPoint(x: 134, y: 38))
            words.addLine(to: CGPoint(x: 144, y: 22))
            words.move(to: CGPoint(x: 128, y: 58))
            words.addLine(to: CGPoint(x: 128.1, y: 58))
            stroke(words, color: ink, in: context)
        }
    }

    private static func drawBand(pose: Pose, isAsleep: Bool, ink: CGColor, page: CGColor, in context: CGContext) {
        let notesMove: PartTransform
        let cheekMove: PartTransform
        let tubaMove: PartTransform
        let bellMove: PartTransform
        switch pose {
        case .card:
            notesMove = .identity
            cheekMove = .identity
            tubaMove = .identity
            bellMove = .identity
        case let .live(loud, time):
            notesMove = PartTransform(
                x: 188, y: 40, turn: sin(time * 5) * 12, wide: min(1, loud * 1.5), down: -loud * 8
            )
            cheekMove = PartTransform(x: 62, y: 138, wide: 0.55 + loud * 0.85)
            tubaMove = PartTransform(x: 134, y: 200, turn: sin(time * 9) * 3 * loud, wide: 1 + loud * 0.05)
            bellMove = PartTransform(x: 134, y: 48, wide: 1 + loud * 0.12, high: 1 + loud * 0.5)
        }

        transformed(notesMove, in: context) {
            let stems = CGMutablePath()
            stems.move(to: CGPoint(x: 182, y: 40))
            stems.addLine(to: CGPoint(x: 182, y: 14))
            stems.addLine(to: CGPoint(x: 202, y: 9))
            stems.addLine(to: CGPoint(x: 202, y: 35))
            stroke(stems, color: ink, in: context)

            for head in [CGRect(x: 170, y: 35, width: 12, height: 12), CGRect(x: 190, y: 30, width: 12, height: 12)] {
                fillAndStroke(CGPath(ellipseIn: head, transform: nil), fill: ink, stroke: ink, in: context)
            }
        }

        let shoulders = CGMutablePath()
        shoulders.move(to: CGPoint(x: 4, y: 220))
        shoulders.addCurve(
            to: CGPoint(x: 50, y: 164), control1: CGPoint(x: 4, y: 176), control2: CGPoint(x: 24, y: 164)
        )
        shoulders.addCurve(
            to: CGPoint(x: 96, y: 220), control1: CGPoint(x: 76, y: 164), control2: CGPoint(x: 96, y: 176)
        )
        fillAndStroke(shoulders, fill: page, stroke: ink, in: context)

        let head = CGPath(ellipseIn: CGRect(x: 10, y: 78, width: 84, height: 84), transform: nil)
        fillAndStroke(head, fill: page, stroke: ink, in: context)

        let hat = CGMutablePath()
        hat.move(to: CGPoint(x: 14, y: 98))
        hat.addCurve(
            to: CGPoint(x: 54, y: 46), control1: CGPoint(x: 12, y: 58), control2: CGPoint(x: 34, y: 46)
        )
        hat.addCurve(
            to: CGPoint(x: 92, y: 96), control1: CGPoint(x: 74, y: 46), control2: CGPoint(x: 94, y: 60)
        )
        hat.addCurve(
            to: CGPoint(x: 14, y: 98), control1: CGPoint(x: 68, y: 86), control2: CGPoint(x: 40, y: 86)
        )
        hat.closeSubpath()
        fillAndStroke(hat, fill: page, stroke: ink, in: context)

        let plume = CGMutablePath()
        plume.move(to: CGPoint(x: 52, y: 46))
        plume.addCurve(
            to: CGPoint(x: 64, y: 20), control1: CGPoint(x: 46, y: 34), control2: CGPoint(x: 52, y: 22)
        )
        plume.addCurve(
            to: CGPoint(x: 52, y: 46), control1: CGPoint(x: 70, y: 30), control2: CGPoint(x: 66, y: 42)
        )
        plume.closeSubpath()
        fillAndStroke(plume, fill: page, stroke: ink, in: context)

        drawEyes([CGPoint(x: 54, y: 114), CGPoint(x: 78, y: 114)], isAsleep: isAsleep, ink: ink, in: context)

        transformed(cheekMove, in: context) {
            let cheek = CGPath(ellipseIn: CGRect(x: 45, y: 125, width: 26, height: 26), transform: nil)
            fillAndStroke(cheek, fill: page, stroke: ink, in: context)
        }

        let mouthpiece = CGMutablePath()
        mouthpiece.move(to: CGPoint(x: 78, y: 140))
        mouthpiece.addLine(to: CGPoint(x: 100, y: 140))
        stroke(mouthpiece, color: ink, width: 9, in: context)

        transformed(tubaMove, in: context) {
            let loop = CGMutablePath()
            loop.move(to: CGPoint(x: 128, y: 128))
            loop.addCurve(
                to: CGPoint(x: 134, y: 202), control1: CGPoint(x: 84, y: 128), control2: CGPoint(x: 84, y: 202)
            )
            loop.addCurve(
                to: CGPoint(x: 140, y: 128), control1: CGPoint(x: 184, y: 202), control2: CGPoint(x: 184, y: 128)
            )
            fillAndStroke(loop, fill: page, stroke: ink, in: context)

            let horn = CGMutablePath()
            horn.move(to: CGPoint(x: 116, y: 164))
            horn.addCurve(
                to: CGPoint(x: 152, y: 164), control1: CGPoint(x: 116, y: 182), control2: CGPoint(x: 152, y: 182)
            )
            horn.addLine(to: CGPoint(x: 152, y: 98))
            horn.addCurve(
                to: CGPoint(x: 178, y: 48), control1: CGPoint(x: 152, y: 72), control2: CGPoint(x: 164, y: 60)
            )
            horn.addLine(to: CGPoint(x: 90, y: 48))
            horn.addCurve(
                to: CGPoint(x: 116, y: 98), control1: CGPoint(x: 104, y: 60), control2: CGPoint(x: 116, y: 72)
            )
            horn.closeSubpath()
            fillAndStroke(horn, fill: page, stroke: ink, in: context)

            transformed(bellMove, in: context) {
                let bell = CGPath(ellipseIn: CGRect(x: 89, y: 38, width: 90, height: 20), transform: nil)
                fillAndStroke(bell, fill: page, stroke: ink, in: context)
            }

            let valves = CGMutablePath()
            for y in [112.0, 124.0, 136.0] {
                valves.move(to: CGPoint(x: 124, y: y))
                valves.addLine(to: CGPoint(x: 144, y: y))
            }
            stroke(valves, color: ink, in: context)
        }
    }

    private static func drawGoose(pose: Pose, isAsleep: Bool, ink: CGColor, page: CGColor, in context: CGContext) {
        let jawMove: PartTransform
        let beakMove: PartTransform
        switch pose {
        case .card:
            jawMove = .identity
            beakMove = .identity
        case let .live(loud, _):
            jawMove = PartTransform(x: 176, y: 88, turn: loud * 30)
            beakMove = PartTransform(x: 176, y: 80, turn: loud * -16)
        }

        let body = CGMutablePath()
        body.move(to: CGPoint(x: 18, y: 322))
        body.addCurve(
            to: CGPoint(x: 6, y: 270), control1: CGPoint(x: 12, y: 300), control2: CGPoint(x: 16, y: 288)
        )
        body.addCurve(
            to: CGPoint(x: 50, y: 256), control1: CGPoint(x: 28, y: 276), control2: CGPoint(x: 38, y: 268)
        )
        body.addCurve(
            to: CGPoint(x: 114, y: 194), control1: CGPoint(x: 74, y: 232), control2: CGPoint(x: 108, y: 232)
        )
        body.addCurve(
            to: CGPoint(x: 92, y: 86), control1: CGPoint(x: 120, y: 158), control2: CGPoint(x: 88, y: 132)
        )
        body.addCurve(
            to: CGPoint(x: 138, y: 36), control1: CGPoint(x: 94, y: 54), control2: CGPoint(x: 114, y: 36)
        )
        body.addCurve(
            to: CGPoint(x: 180, y: 78), control1: CGPoint(x: 162, y: 36), control2: CGPoint(x: 180, y: 54)
        )
        body.addCurve(
            to: CGPoint(x: 172, y: 118), control1: CGPoint(x: 180, y: 92), control2: CGPoint(x: 172, y: 102)
        )
        body.addCurve(
            to: CGPoint(x: 206, y: 214), control1: CGPoint(x: 172, y: 150), control2: CGPoint(x: 202, y: 166)
        )
        body.addCurve(
            to: CGPoint(x: 192, y: 322), control1: CGPoint(x: 210, y: 254), control2: CGPoint(x: 200, y: 290)
        )
        fillAndStroke(body, fill: page, stroke: ink, in: context)

        let wing = CGMutablePath()
        wing.move(to: CGPoint(x: 62, y: 300))
        wing.addCurve(
            to: CGPoint(x: 158, y: 282), control1: CGPoint(x: 72, y: 256), control2: CGPoint(x: 124, y: 246)
        )
        wing.addCurve(
            to: CGPoint(x: 132, y: 304), control1: CGPoint(x: 136, y: 282), control2: CGPoint(x: 130, y: 292)
        )
        wing.addCurve(
            to: CGPoint(x: 100, y: 316), control1: CGPoint(x: 114, y: 298), control2: CGPoint(x: 104, y: 304)
        )
        stroke(wing, color: ink, in: context)

        transformed(jawMove, in: context) {
            let jaw = CGMutablePath()
            jaw.move(to: CGPoint(x: 176, y: 86))
            jaw.addLine(to: CGPoint(x: 214, y: 92))
            jaw.addCurve(
                to: CGPoint(x: 174, y: 100), control1: CGPoint(x: 206, y: 104), control2: CGPoint(x: 190, y: 106)
            )
            jaw.closeSubpath()
            fillAndStroke(jaw, fill: ink, stroke: ink, in: context)
        }

        transformed(beakMove, in: context) {
            let beak = CGMutablePath()
            beak.move(to: CGPoint(x: 176, y: 64))
            beak.addCurve(
                to: CGPoint(x: 222, y: 86), control1: CGPoint(x: 194, y: 66), control2: CGPoint(x: 212, y: 74)
            )
            beak.addCurve(
                to: CGPoint(x: 174, y: 86), control1: CGPoint(x: 208, y: 92), control2: CGPoint(x: 190, y: 90)
            )
            beak.closeSubpath()
            fillAndStroke(beak, fill: ink, stroke: ink, in: context)
        }

        drawEyes([CGPoint(x: 148, y: 70)], radius: 6, isAsleep: isAsleep, ink: ink, in: context)

        let brow = CGMutablePath()
        brow.move(to: CGPoint(x: 132, y: 52))
        brow.addQuadCurve(to: CGPoint(x: 160, y: 49), control: CGPoint(x: 144, y: 42))
        stroke(brow, color: ink, in: context)
    }

    // MARK: - Drawing helpers

    private static func fitted(viewBox: CGRect, into rect: CGRect, in context: CGContext, draw: () -> Void) {
        guard rect.width > 0, rect.height > 0, viewBox.width > 0, viewBox.height > 0 else { return }
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.midX - viewBox.midX * scale
        let dy = rect.midY - viewBox.midY * scale
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: dx, y: dy)
        context.scaleBy(x: scale, y: scale)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        draw()
    }

    private static func transformed(_ part: PartTransform, in context: CGContext, draw: () -> Void) {
        // Skip collapsed parts (such as notes or speech marks at silence) to avoid a singular CTM.
        guard abs(part.wide) > 0.001, abs(part.high) > 0.001 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: part.x + part.right, y: part.y + part.down)
        if part.turn != 0 { context.rotate(by: part.turn * .pi / 180) }
        if part.wide != 1 || part.high != 1 { context.scaleBy(x: part.wide, y: part.high) }
        context.translateBy(x: -part.x, y: -part.y)
        draw()
    }

    private static func drawEyes(
        _ places: [CGPoint], radius: CGFloat = 4.5, isAsleep: Bool, ink: CGColor, in context: CGContext
    ) {
        if isAsleep {
            let shut = CGMutablePath()
            for at in places {
                shut.move(to: CGPoint(x: at.x - 7, y: at.y))
                shut.addQuadCurve(to: CGPoint(x: at.x + 7, y: at.y), control: CGPoint(x: at.x, y: at.y + 6))
            }
            stroke(shut, color: ink, in: context)
        } else {
            context.setFillColor(ink)
            for at in places {
                context.fillEllipse(
                    in: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2)
                )
            }
        }
    }

    private static func fill(_ path: CGPath, color: CGColor, in context: CGContext) {
        context.setFillColor(color)
        context.addPath(path)
        context.fillPath()
    }

    private static func stroke(_ path: CGPath, color: CGColor, width: CGFloat = lineWidth, in context: CGContext) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.addPath(path)
        context.strokePath()
        if width != lineWidth { context.setLineWidth(lineWidth) }
    }

    private static func fillAndStroke(_ path: CGPath, fill: CGColor, stroke: CGColor, in context: CGContext) {
        context.setFillColor(fill)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(stroke)
        context.addPath(path)
        context.strokePath()
    }
}
