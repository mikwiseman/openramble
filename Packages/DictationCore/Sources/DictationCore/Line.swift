import CoreGraphics
import Foundation

/// The line a voice leaves: a small row of reeds for one dictation. Every reed
/// is its own moment, as tall as the voice was loud then, so what one sees is
/// how it was said, and never what was said.
///
/// The Swift side of `apps/desktop/ui/line.js`, which is the source of truth;
/// `design/motion/golden.json` holds both to the same numbers.
public struct ReedLine: Equatable, Sendable {
    public struct Reed: Equatable, Sendable {
        public let x, length, width, lean, ink: Double
    }

    /// Points between two reeds.
    public static let gap = 3.0
    /// Points, and no reed is taller.
    public static let height = 22.0
    /// Points, the thickness of a reed.
    public static let thickness = 1.5
    /// Reeds in the shortest line: with fewer it is no line.
    public static let short = 12
    /// Reeds in the longest one, from 39 seconds on.
    public static let long = 100

    public let width, height: Double
    public let reeds: [Reed]

    /// The line of a dictation. `wind` is its loudness in equal parts, first to
    /// last, in half decibels below the loudest a file can hold: 0 is that, 255
    /// is silence. A row with less `room` than the line is long gets one of
    /// fewer reeds. A much taller line asks for thicker ones.
    public init(
        wind: [UInt8], room: Double = .infinity, height: Double = height, gap: Double = gap,
        thickness: Double = thickness, seed: UInt32 = 7
    ) {
        var chance = ReedField.Chance(seed: seed)
        let most = min(Double(wind.count), max(0, room / gap))
        let parts = Self.fewer(wind, max(Self.short, Int(most)))
        reeds = Self.gusts(parts).enumerated().map { at, gust in
            // Silence is a stub and a voice is a reed: the louder, the taller,
            // the darker and the deeper. The order of the random numbers is part
            // of the drawing.
            let length = height * (0.1 + 0.9 * gust) * (0.92 + 0.16 * chance.next())
            let width = thickness * (0.7 + 0.5 * gust) * (0.9 + 0.2 * chance.next())
            let lean = 0.12 + 0.55 * gust + (chance.next() - 0.5) * 0.1
            return Reed(
                x: (Double(at) + 0.5) * gap, length: length, width: width, lean: lean, ink: min(1, 0.35 + 0.65 * gust)
            )
        }
        width = Double(reeds.count) * gap
        self.height = height
    }

    /// How many reeds a dictation of `seconds` leaves: 36 for five seconds, 51
    /// for ten. Twice as long is not twice as wide, or an hour would leave a
    /// dictation nothing.
    public static func reeds(in seconds: Double) -> Int {
        let many = 16 * max(0, seconds.isNaN ? 0 : seconds).squareRoot()
        return Int(clamped(many, Double(short), Double(long)) + 0.5)
    }

    /// `wind` in `count` parts, where a row has no room for all of it.
    private static func fewer(_ wind: [UInt8], _ count: Int) -> [Double] {
        guard wind.count > count else { return wind.map(Double.init) }
        return (0..<count).map { at in
            let part = wind[at * wind.count / count..<(at + 1) * wind.count / count]
            let power = part.reduce(0.0) { $0 + pow(10, -Double($1) / 20) }
            return -20 * log10(power / Double(part.count))
        }
    }

    /// How far each moment stands out of its dictation, 0 to a little over 1.
    /// The loud part of a dictation is its own measure, so a quiet microphone
    /// leaves as clear a line as a close one. A sound that never changes, such
    /// as a fan, does not stand out of itself: it leaves none.
    static func gusts(_ wind: [UInt8]) -> [Double] { gusts(wind.map(Double.init)) }

    private static func gusts(_ wind: [Double]) -> [Double] {
        guard !wind.isEmpty else { return [] }
        let loudness = wind.map { pow(10, -$0 / 40) }
        let sorted = loudness.sorted()
        /// The value that `share` of all lie below.
        func below(_ share: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))] }
        let loud = below(0.95), quiet = below(0.1)
        let changes = min(1, 2 * (1 - quiet / loud))
        let ground = quiet * 0.8
        return loudness.map { changes * pow(clamped(($0 - ground) / (loud - ground), 0, 1.15), 0.6) }
    }
}

// MARK: - Drawing

extension ReedLine {
    /// Where a reed stands.
    public struct Stand: Equatable, Sendable {
        public let foot, belly, tip: CGPoint
    }

    /// Where reed `at` stands. While the line plays, `played` of it has been
    /// heard, 0 to 1, and a gust goes through the reeds at that place. The line
    /// of a new dictation grows, `grown` 0 to 1, from its first reed to its last.
    public func stand(_ at: Int, played: Double? = nil, grown: Double = 1) -> Stand {
        let reed = reeds[at]
        let turn = (Double(at) + 0.5) / Double(reeds.count)
        let long = reed.length * eased(clamped((grown * 1.25 - turn) * 5))
        var high = reed.lean
        if let played {
            let away = (turn - played) * Double(reeds.count) / 1.8
            high += 0.34 * exp(-away * away)
        }
        let low = high * 0.3
        let y = height - 1
        return Stand(
            foot: CGPoint(x: reed.x, y: y),
            belly: CGPoint(x: reed.x + sin(low) * long * 0.52, y: y - cos(low) * long * 0.52),
            tip: CGPoint(x: reed.x + sin(high) * long, y: y - cos(high) * long)
        )
    }

    /// The reeds of one ink, which are filled together.
    struct Shape {
        let ink: Double
        let path: CGPath
    }

    /// Finer than an eye can tell.
    private static let shades = 40.0

    /// The line as it is now, its left end at the origin, the palest reeds
    /// first. What has been heard is dark and the rest is pale. With `isStill`,
    /// for Reduce Motion, no reed moves.
    func shapes(played: Double? = nil, grown: Double = 1, isStill: Bool = false) -> [Shape] {
        var paths: [Int: CGMutablePath] = [:]
        for (at, reed) in reeds.enumerated() {
            let stand = isStill ? stand(at) : stand(at, played: played, grown: grown)
            guard stand.tip.y != stand.foot.y else { continue } // not out of the ground yet
            let turn = (Double(at) + 0.5) / Double(reeds.count)
            let ink = turn <= played ?? 1 ? reed.ink : reed.ink * 0.36
            let shade = Int((ink * Self.shades).rounded())
            let path = paths[shade] ?? CGMutablePath()
            paths[shade] = path
            blade(in: path, foot: stand.foot, belly: stand.belly, tip: stand.tip, thick: reed.width, taper: 0.35)
        }
        return paths.sorted { $0.key < $1.key }.map { Shape(ink: Double($0.key) / Self.shades, path: $0.value) }
    }

    /// Paints the line into a context whose origin is the top left corner.
    public func draw(
        in context: CGContext, ink: CGColor, played: Double? = nil, grown: Double = 1, isStill: Bool = false
    ) {
        for shape in shapes(played: played, grown: grown, isStill: isStill) {
            context.setFillColor(ink.copy(alpha: ink.alpha * shape.ink) ?? ink)
            context.addPath(shape.path)
            context.fillPath()
        }
    }
}

// MARK: - Listening

/// Measures how loud each part of a sound is while the sound goes by in blocks,
/// so an hour of it is never in memory.
public struct WindMeter {
    private let frames, channels: Int
    /// The squares of the samples of each part.
    private var power: [Int64]
    /// Samples heard so far, of all channels.
    private var heard = 0

    /// For a sound of `frames` moments that leaves so many `reeds`.
    public init(frames: Int, channels: Int = 1, reeds: Int) {
        self.frames = max(0, frames)
        self.channels = max(1, channels)
        power = [Int64](repeating: 0, count: max(0, reeds))
    }

    /// The first sample of a part.
    private func start(_ part: Int) -> Int { part * frames / power.count * channels }

    /// Hears the next samples. More than the sound has are passed over.
    public mutating func hear(_ samples: UnsafeBufferPointer<Int16>) {
        guard !power.isEmpty, frames > 0 else { return }
        let end = min(heard + samples.count, frames * channels)
        // The part in which the first of them lies.
        var part = min(power.count - 1, heard / channels * power.count / frames)
        while part + 1 < power.count, start(part + 1) <= heard { part += 1 }
        var at = heard
        while at < end {
            let last = part + 1 < power.count ? min(end, start(part + 1)) : end
            var sum: Int64 = 0
            var one = at - heard
            while one < last - heard {
                let sample = Int32(samples[one])
                sum &+= Int64(sample &* sample)
                one += 1
            }
            power[part] += sum
            at = last
            part += 1
        }
        heard = end
    }

    /// The mean power of each part, in half decibels below the loudest a file
    /// can hold: 0 is that, 255 is silence.
    public var wind: [UInt8] {
        power.indices.map { part in
            let samples = start(part + 1) - start(part)
            guard power[part] > 0, samples > 0 else { return 255 }
            let mean = Double(power[part]) / Double(1 << 30) / Double(samples)
            return UInt8(clamped((-20 * log10(mean) + 0.5).rounded(.down), 0, 255))
        }
    }
}

extension ReedLine {
    /// The wind of a WAV file of 16-bit samples, which is what a dictation is
    /// kept as. `nil`, and no line, when it holds no sound, cannot be read or is
    /// something else, and when the task that asks is cancelled.
    ///
    /// Read in blocks and not mapped: a file that is cut short, or a disk that
    /// is pulled out, while it is being read then only costs the line. In a
    /// mapping it would end the app.
    ///
    /// A line that fills its row asks for `least` reeds, however short the sound.
    public static func wind(of file: URL, atLeast least: Int = short) -> [UInt8]? {
        guard file.isFileURL, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let sound = Sound(handle) else { return nil }
        let frames = sound.bytes / 2 / sound.channels
        guard frames > 0, (try? handle.seek(toOffset: UInt64(sound.start))) != nil else { return nil }

        let reeds = max(least, Self.reeds(in: Double(frames) / Double(sound.rate)))
        var meter = WindMeter(frames: frames, channels: sound.channels, reeds: reeds)
        var left = frames * sound.channels * 2
        while left > 0 {
            guard !Task.isCancelled else { return nil }
            // Each block is let go before the next one is read.
            let isHeard = autoreleasepool {
                guard let block = try? handle.read(upToCount: min(left, 1 << 18)), !block.isEmpty,
                      block.count == left || block.count.isMultiple(of: 2)
                else { return false }
                block.withUnsafeBytes { meter.hear($0.bindMemory(to: Int16.self)) }
                left -= block.count
                return true
            }
            guard isHeard else { return nil }
        }
        return meter.wind
    }

    /// Where the sound is in a WAV file, and what it is made of.
    private struct Sound {
        var rate = 0, channels = 0
        var start = 0, bytes = 0

        init?(_ handle: FileHandle) {
            guard let size = try? Int(handle.seekToEnd()), let head = Self.read(handle, at: 0, 12),
                  head.prefix(4) == Data("RIFF".utf8), head.suffix(4) == Data("WAVE".utf8)
            else { return nil }
            var at = 12
            while let chunk = Self.read(handle, at: at, 8) {
                let length = Int(chunk.number(4, bytes: 4))
                at += 8
                if chunk.prefix(4) == Data("fmt ".utf8) {
                    guard let format = Self.read(handle, at: at, 16) else { return nil }
                    // Whole numbers of 16 bits.
                    guard format.number(0, bytes: 2) == 1, format.number(14, bytes: 2) == 16 else { return nil }
                    channels = Int(format.number(2, bytes: 2))
                    rate = Int(format.number(4, bytes: 4))
                } else if chunk.prefix(4) == Data("data".utf8) {
                    start = at
                    // A recording that was cut off says nothing of its length.
                    bytes = length == 0 ? size - at : min(length, size - at)
                    guard rate > 0, channels > 0, bytes > 0 else { return nil }
                    return
                }
                at += length + length % 2
            }
            return nil
        }

        private static func read(_ handle: FileHandle, at place: Int, _ count: Int) -> Data? {
            guard (try? handle.seek(toOffset: UInt64(place))) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count else { return nil }
            return data
        }
    }
}

private extension Data {
    /// A whole number, its smallest byte first, as WAV files hold them.
    func number(_ place: Int, bytes: Int) -> UInt32 {
        (0..<bytes).reduce(0) { $0 | UInt32(self[startIndex + place + $1]) << (8 * UInt32($1)) }
    }
}
