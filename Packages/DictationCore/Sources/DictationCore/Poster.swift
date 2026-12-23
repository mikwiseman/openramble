import CoreGraphics
import Foundation

/// One day of the page of a year, as numbers.
public struct YearDay: Equatable, Sendable {
    /// The day as YYYYMMDD.
    public let day: Int
    public let words, takes: Int

    public init(day: Int, words: Int, takes: Int) {
        self.day = day
        self.words = words
        self.takes = takes
    }

    fileprivate var month: Int { day / 100 }
    private var date: RambleDay? { RambleDay(year: day / 10_000, month: month % 100, day: day % 100) }
    /// There a new week begins. The first day of 1970 was a Thursday.
    fileprivate var isMonday: Bool { ((date?.serial ?? 0) + 3) % 7 == 0 }

    /// How deep each day bends: by the words said in one breath, against the
    /// middle one of all these days. 0 a day without words, 1 nobody reaches.
    public static func winds(of days: [YearDay]) -> [Double] {
        func breath(_ day: YearDay) -> Double { Double(day.words) / Double(max(1, day.takes)) }
        let breaths = days.filter { $0.words > 0 }.map(breath).sorted()
        let usual = breaths.isEmpty ? 1 : breaths[breaths.count / 2]
        return days.map { day in
            guard day.words > 0 else { return 0 }
            let wind = breath(day) / (breath(day) + usual)
            return wind * wind
        }
    }

    /// Noon of that day, to write its month with.
    public func noon(timeZone: TimeZone = .current) -> Date { (date ?? RambleDay(serial: 0)).noon(timeZone: timeZone) }
}

/// A year of one person's speaking as a page of writing that nobody can read:
/// one reed for every day, a week is a word and a month is a line. The more was
/// said that day, the taller the reed. The longer the person spoke in one
/// breath, the deeper it bends. Nothing in it says what was said.
///
/// The sun stands where the tip of the best day is. It is the recording light,
/// on the day on which the most words were spoken into an open microphone.
///
/// The Swift side of `apps/desktop/ui/poster.js`, which is the source of truth;
/// `design/motion/golden.json` holds both to the same numbers.
public struct YearPage: Equatable, Sendable {
    public struct Reed: Equatable, Sendable {
        public let x, y, length, lean, width, ink: Double
        /// When it is written: 0 the first day, 1 after the last.
        public let turn: Double
    }

    public struct Sun: Equatable, Sendable {
        public let x, y, radius, turn: Double
    }

    /// The picture, in points. It is saved at twice that.
    public static let size = CGSize(width: 1080, height: 1350)

    public let width, height: Double
    public let reeds: [Reed]
    public let sun: Sun?
    /// The edges of the writing, and the line the words under it stand on.
    public let left, right, base: Double

    /// `days` go from the first of a month to the last one there is, without a
    /// gap. Up to twelve months fit a page.
    public init(days: [YearDay], width: Double = size.width, height: Double = size.height, seed: UInt32 = 7) {
        var chance = ReedField.Chance(seed: seed)
        let months = Double(max(1, Set(days.map(\.month)).count))
        let space = 1.2 // between two weeks, in days
        let side = width * 0.1
        // The last reeds bend beyond the line: they get a little room there.
        let step = (width * 0.97 - side * 2) / (31 + 4.4 * space)
        // One month alone is large, and a whole year is a full page.
        let row = min(height * 0.76 / months, step * 17)
        let top = height * 0.09 + (height * 0.76 - row * months) * 0.55
        let tall = min(row * 1.55, step * 20)
        let best = max(1, days.map(\.words).max() ?? 0)
        let winds = YearDay.winds(of: days)

        var line = 0.0
        var along = 0.0
        var reeds: [Reed] = []
        for (at, day) in days.enumerated() {
            if at > 0, day.month != days[at - 1].month {
                line += 1
                along = 0
            } else if at > 0, day.isMonday {
                along += space
            }
            let x = side + (along + 0.5) * step
            let y = top + row * (line + 1)
            let turn = Double(at) / Double(days.count)
            along += 1
            // A day without words is a dot.
            guard day.words > 0 else {
                reeds.append(Reed(x: x, y: y, length: step * 0.1, lean: 0, width: step * 0.16, ink: 0.35, turn: turn))
                continue
            }
            let much = (Double(day.words) / Double(best)).squareRoot()
            // The order of the random numbers is part of the drawing.
            let length = tall * (0.12 + 0.88 * much) * (0.96 + 0.08 * chance.next())
            let lean = 0.08 + winds[at] + (chance.next() - 0.5) * 0.08
            // At the end of a line it bends no further than the page goes.
            let end = clamped((width - side * 0.7 - x) / length)
            reeds.append(Reed(
                x: x, y: y, length: length, lean: min(lean, asin(end)), width: step * (0.3 + 0.24 * much),
                ink: 0.62 + 0.38 * much, turn: turn
            ))
        }

        if let chief = days.firstIndex(where: { $0.words == best }).map({ reeds[$0] }) {
            let radius = clamped(row * 0.62, width * 0.05, width * 0.085)
            sun = Sun(
                x: min(chief.x + sin(chief.lean) * chief.length * 0.9, width - radius - side * 0.3),
                y: max(chief.y - cos(chief.lean) * chief.length * 0.9, radius + side * 0.3),
                radius: radius, turn: chief.turn
            )
        } else {
            sun = nil
        }
        self.width = width
        self.height = height
        self.reeds = reeds
        left = side
        right = width - side
        base = height * 0.93
    }

    /// Paints the writing and its sun into a context whose origin is the top
    /// left corner. `grown` goes from 0, an empty page, to 1: it is written from
    /// its first day to its last.
    public func draw(in context: CGContext, paint: ReedField.Paint, grown: Double = 1) {
        func up(_ turn: Double) -> Double { eased(clamped((grown * 1.25 - turn) * 5)) }
        if let sun, let red = paint.sun, up(sun.turn) > 0 {
            let radius = sun.radius
            let y = sun.y + (1 - up(sun.turn)) * height * 0.02
            context.setFillColor(red.copy(alpha: up(sun.turn)) ?? red)
            context.fillEllipse(in: CGRect(x: sun.x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        for reed in reeds {
            let long = reed.length * up(reed.turn)
            guard long > 0 else { continue }
            let low = reed.lean * 0.3
            let path = CGMutablePath()
            blade(
                in: path, foot: CGPoint(x: reed.x, y: reed.y),
                belly: CGPoint(x: reed.x + sin(low) * long * 0.52, y: reed.y - cos(low) * long * 0.52),
                tip: CGPoint(x: reed.x + sin(reed.lean) * long, y: reed.y - cos(reed.lean) * long),
                thick: reed.width, taper: 0.3
            )
            context.setFillColor(paint.ink.copy(alpha: reed.ink) ?? paint.ink)
            context.addPath(path)
            context.fillPath()
        }
    }
}

extension YearPage {
    /// The months under the page say a year that both share once: "янв. 2026 г. –
    /// дек. 2026 г.", as newer systems write it, becomes "янв. – дек. 2026 г.".
    /// The dash between them is short or long, as the system has it.
    /// `year` is that of the last month. Every other text stays as it is.
    public static func yearOnce(_ span: String, year: Int) -> String {
        span.replacingOccurrences(
            of: #"^(\p{L}+\.?)[\s\p{Z}]\#(year)[^–—]*?([\s\p{Z}]*[–—].*\#(year))"#,
            with: "$1$2", options: .regularExpression
        )
    }
}
