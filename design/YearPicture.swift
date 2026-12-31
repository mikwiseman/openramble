import DictationCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A year as a page of writing that nobody can read: one reed for every day, a
/// week is a word and a month is a line. The same picture on Mac and iPhone;
/// what it draws is in DictationCore, and the rules are in
/// `design/motion/README.md`.
struct YearPicture: View {
    enum Growing {
        /// The page is still empty.
        case waits
        /// It is written from its first day to its last, once.
        case grows
        /// All of it is there.
        case done
    }

    /// Seconds in which the page is written.
    private static let writing = 1.6
    static let shape = YearPage.size.width / YearPage.size.height

    let days: [YearDay]
    /// "87,290 words".
    let words: String
    var growing = Growing.done
    /// On paper, for a file: a layer of its own is never part of one.
    var isOnPaper = false

    @State private var growth = Growth()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Bauspiel.Palette.page
            if isOnPaper { paper } else { live }
            YearCaption(words: words, span: Self.span(days, locale: locale))
        }
        .aspectRatio(Self.shape, contentMode: .fit)
        .accessibilityHidden(true)
    }

    @Environment(\.locale) private var locale
    @Environment(\.self) private var environment

    private var live: some View {
        FieldSurface(ink: Bauspiel.Palette.ink, sun: Bauspiel.Brand.dot) {
            growing == .grows && !still && !growth.isDone ? 60 : 0
        } picture: { width, height, time in
            guard width > 0, height > 0 else { return nil }
            if growing == .done || still { growth.finish() }
            return Moment(
                page: YearPage(days: days, width: width, height: height),
                grown: growing == .waits && !still ? 0 : growth.amount(at: time, seconds: Self.writing)
            )
        }
        .allowsHitTesting(false)
    }

    private var paper: some View {
        Canvas { context, size in
            context.withCGContext { canvas in
                if environment.layoutDirection == .rightToLeft {
                    canvas.translateBy(x: size.width, y: 0)
                    canvas.scaleBy(x: -1, y: 1)
                }
                YearPage(days: days, width: size.width, height: size.height).draw(in: canvas, paint: .init(
                    ink: Bauspiel.Palette.ink.resolve(in: environment).cgColor,
                    sun: Bauspiel.Brand.dot.resolve(in: environment).cgColor
                ))
            }
        }
    }

    private struct Moment: ReedDrawing {
        let page: YearPage
        let grown: Double
        func draw(in context: CGContext, paint: ReedField.Paint) { page.draw(in: context, paint: paint, grown: grown) }
    }

    /// "Jan – Dec 2026", or "December 2026" for one month alone.
    static func span(_ days: [YearDay], locale: Locale) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        guard first.day / 100 != last.day / 100 else {
            return last.noon().formatted(.dateTime.month(.wide).year().locale(locale).startingALine)
        }
        let months = (first.noon()..<last.noon()).formatted(Date.IntervalFormatStyle(locale: locale).month(.abbreviated).year())
        return YearPage.yearOnce(months, year: last.day / 10_000)
    }

    /// "Ramble 2026.png".
    static func fileName(_ days: [YearDay]) -> String { "Ramble \((days.last?.day ?? 0) / 10_000).png" }

    /// The picture as a PNG file of 2160 by 2700 points, in the colours and the
    /// direction of the page it comes from.
    @MainActor
    static func png(_ days: [YearDay], words: String, in environment: EnvironmentValues) -> Data? {
        image(days, words: words, in: environment).flatMap(png)
    }

    /// The same before it is packed. Only this needs the main actor. The
    /// processor draws it: graphics that are busy, or that a phone forbids once
    /// the app has left the screen, hand over an image with nothing in it.
    @MainActor
    static func image(_ days: [YearDay], words: String, in environment: EnvironmentValues) -> CGImage? {
        let picture = YearPicture(days: days, words: words, isOnPaper: true)
            .frame(width: YearPage.size.width, height: YearPage.size.height)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.locale, environment.locale)
        let scale = 2.0
        var image: CGImage?
        ImageRenderer(content: picture).render(rasterizationScale: scale) { size, draw in
            guard let colours = CGColorSpace(name: CGColorSpace.sRGB), let sheet = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                bitsPerComponent: 8, bytesPerRow: 0, space: colours, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return }
            sheet.scaleBy(x: scale, y: scale)
            draw(sheet)
            image = sheet.makeImage()
        }
        return image
    }

    nonisolated static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

/// What stands under the writing: how much was said and in which months, and
/// at the other end where the picture is from. It is part of the drawing, so it
/// grows with the picture and not with the person's text size.
private struct YearCaption: View {
    let words, span: String
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Canvas { context, size in
            let page = YearPage(days: [], width: size.width, height: size.height)
            let isMirrored = direction == .rightToLeft
            let room = page.right - page.left
            // In a language with long words all of it is a little smaller.
            var letters = size.width * 0.026
            var line = Line(self, letters, context)
            while line.width > room, letters > size.width * 0.01 {
                letters *= 0.96
                line = Line(self, letters, context)
            }

            func write(_ part: Part, from start: Double) {
                let left = isMirrored ? page.left + page.right - start - part.width : start
                context.draw(part.text, at: CGPoint(x: left, y: page.base - part.rise), anchor: .topLeading)
            }
            write(line.words, from: page.left)
            write(line.span, from: page.left + line.words.width + line.gap)
            write(line.address, from: page.right - line.mark * 1.35 - line.address.width)

            let corner = CGPoint(x: isMirrored ? page.left : page.right - line.mark, y: page.base - line.mark * 14 / 16)
            let place = CGAffineTransform(translationX: corner.x, y: corner.y).scaledBy(x: line.mark / 16, y: line.mark / 16)
            context.fill(Self.mark.applying(place), with: .color(Bauspiel.Palette.ink))
        }
    }

    private struct Part {
        let text: GraphicsContext.ResolvedText
        /// From its upper edge down to the line it stands on.
        let width, rise: Double

        init(_ words: String, _ face: String, _ size: Double, _ colour: Color, _ context: GraphicsContext) {
            text = context.resolve(Text(verbatim: words).font(OnestCascade.font(face, size: size)).foregroundStyle(colour))
            let all = CGSize(width: CGFloat.infinity, height: .infinity)
            width = text.measure(in: all).width
            rise = text.firstBaseline(in: all)
        }
    }

    private struct Line {
        let words, span, address: Part
        /// Between the words and the months, and the size of the mark.
        let gap, mark: Double

        /// With a clear space between its two ends.
        var width: Double { words.width + gap + span.width + gap * 2 + address.width + mark * 1.35 }

        init(_ caption: YearCaption, _ size: Double, _ context: GraphicsContext) {
            let pale = Bauspiel.Palette.ink.opacity(0.55)
            words = Part(caption.words, Bauspiel.Typography.labelFace, size, Bauspiel.Palette.ink, context)
            span = Part(caption.span, Bauspiel.Typography.textFace, size, pale, context)
            address = Part("ramble.is", Bauspiel.Typography.textFace, size, pale, context)
            gap = size * 0.77
            mark = size * 1.385
        }
    }

    /// The mark of Ramble on a grid of 16 (`design/marks/states/mark-ready.svg`).
    private static let mark: Path = {
        var mark = Path()
        mark.move(to: CGPoint(x: 1, y: 3.5))
        mark.addLine(to: CGPoint(x: 4.5, y: 3.5))
        mark.addLine(to: CGPoint(x: 4.5, y: 5.5))
        mark.addCurve(to: CGPoint(x: 9.5, y: 2), control1: CGPoint(x: 5.6, y: 3.3), control2: CGPoint(x: 7.4, y: 2))
        mark.addLine(to: CGPoint(x: 9.5, y: 6.5))
        mark.addCurve(to: CGPoint(x: 5, y: 11), control1: CGPoint(x: 6.4, y: 6.5), control2: CGPoint(x: 5, y: 8))
        mark.addLine(to: CGPoint(x: 5, y: 14))
        mark.addLine(to: CGPoint(x: 1, y: 14))
        mark.closeSubpath()
        mark.addEllipse(in: CGRect(x: 11.25, y: 2.5, width: 3.5, height: 3.5))
        return mark
    }()
}
