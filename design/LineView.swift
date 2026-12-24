import AVFoundation
import DictationCore
import SwiftUI

/// The line a voice left: a small row of reeds, one for each moment of a
/// dictation. The same view on Mac and iPhone; what it draws is in
/// DictationCore, and the rules are in `design/motion/README.md`.
///
/// It is drawn once and then stands. Only while it plays, and while the line of
/// a new dictation grows, does it draw more pictures. It says nothing to a
/// screen reader: the time and the length beside it do.
struct LineView: View {
    /// Seconds in which the line of a new dictation grows.
    private static let growing = 0.7

    /// How loud each moment was.
    let wind: [UInt8]
    var height = ReedLine.height
    var gap = ReedLine.gap
    var thickness = ReedLine.thickness
    /// Grows from its first reed to its last, once.
    var grows = false
    /// Fades in, where its row was on the screen before it. One that grows does
    /// not.
    var fadesIn = false
    /// Its sound goes on now, so the place that is heard moves.
    var isPlaying = false
    /// How much of the sound has been heard, 0 to 1, and `nil` while none of it
    /// is played. Asked once for every picture, so a sound that plays never
    /// makes the page around the line compose itself again.
    var played: @MainActor () -> Double? = { nil }

    @State private var growth = Growth()
    @State private var planted = Planted()
    @Environment(\.accessibilityReduceMotion) private var still

    /// The last reed bends beyond its own place: so much room it needs there.
    static func reach(_ height: Double) -> Double { height * 0.7 }
    private var reach: Double { Self.reach(height) }
    /// How long the line is where it has the room.
    var width: Double { Double(wind.count) * gap + reach }

    /// What the layout may take from a row when it moves both its edges to whole
    /// pixels: half a point at each side on a screen of single pixels.
    private static let rounding = 1.0
    /// The part of a row of `width` in which reeds stand. A line that fits
    /// exactly must not lose a reed to the rounding.
    private func ground(in width: Double) -> Double { width - reach + Self.rounding }

    /// How long its reeds are in a row of `room`, first to last.
    func length(in room: Double) -> Double {
        Double(min(wind.count, max(ReedLine.short, Int(ground(in: room) / gap)))) * gap
    }

    /// With fewer reeds than this it is no line.
    static func least(gap: Double = ReedLine.gap, height: Double = ReedLine.height) -> Double {
        Double(ReedLine.short) * gap + reach(height)
    }

    var body: some View {
        FieldSurface(ink: Bauspiel.Palette.ink, fadesIn: fadesIn && !grows) {
            isPlaying || grows && !still && !growth.isDone ? 60 : 0
        } picture: { width, height, time in
            // A row too narrow for a line has nothing that could grow.
            guard width + Self.rounding >= Self.least(gap: gap, height: height) else {
                growth.finish()
                return nil
            }
            if !grows || still { growth.finish() }
            return Moment(
                line: planted.line(wind, room: ground(in: width), height: height, gap: gap, thickness: thickness),
                played: played(), grown: growth.amount(at: time, seconds: Self.growing), isStill: still
            )
        }
        .frame(maxWidth: width)
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private struct Moment: ReedDrawing {
        let line: ReedLine
        let played: Double?
        let grown: Double
        let isStill: Bool

        func draw(in context: CGContext, paint: ReedField.Paint) {
            line.draw(in: context, ink: paint.ink, played: played, grown: grown, isStill: isStill)
        }
    }

    /// The line between two pictures.
    @MainActor
    private final class Planted {
        private struct Ground: Equatable { let wind: [UInt8], reeds: Int, height, gap, thickness: Double }
        private var ground: Ground?
        private var line = ReedLine(wind: [])

        func line(_ wind: [UInt8], room: Double, height: Double, gap: Double, thickness: Double) -> ReedLine {
            let here = Ground(
                wind: wind, reeds: min(wind.count, Int(room / gap)), height: height, gap: gap, thickness: thickness
            )
            if here != ground {
                ground = here
                line = ReedLine(wind: wind, room: room, height: height, gap: gap, thickness: thickness)
            }
            return line
        }
    }
}

// MARK: - The line beside a dictation in a list

/// The line of a dictation in a list. It measures the sound when its row comes
/// onto the screen, away from the thread that draws. Its room is there from the
/// start, so nothing moves when the line arrives.
struct LineSignature: View {
    let id: UUID
    let file: URL
    var height = ReedLine.height
    /// The dictation was just made: its line grows in place of fading in.
    var isNew = false

    /// The one that came while this row is on the screen.
    @State private var measured: [UInt8]?

    var body: some View {
        let wind = measured ?? LineShelf.shared.known(id)
        // Over its room and not in it, so a row is not set again when it comes.
        Color.clear.frame(height: height).overlay(alignment: .leading) {
            if let wind { LineView(wind: wind, height: height, grows: isNew, fadesIn: measured != nil) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: file) {
            let found = await LineShelf.shared.wind(of: id, in: file)
            guard !Task.isCancelled, found != wind else { return }
            measured = found
        }
    }
}

/// The wind of the sounds whose lines were on the screen. It is kept in memory
/// only, and a sound that has changed is measured again.
@MainActor
final class LineShelf {
    static let shared = LineShelf()

    /// What a file is before it is read: the same size and date are the same sound.
    struct Stamp: Equatable, Sendable {
        let size: Int, changed: Date

        init?(_ file: URL) {
            guard let about = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let size = about[.size] as? NSNumber, let changed = about[.modificationDate] as? Date else { return nil }
            (self.size, self.changed) = (size.intValue, changed)
        }
    }

    struct Sound: Equatable, Sendable {
        let stamp: Stamp
        /// `nil` for a sound that leaves no line. It is not asked again.
        let wind: [UInt8]?
    }

    /// One sound after the other, and never on the main actor.
    private actor Ear {
        func hear(_ file: URL, atLeast least: Int, unless known: Sound?) -> Sound? {
            guard !Task.isCancelled, let stamp = Stamp(file) else { return nil }
            if let known, known.stamp == stamp { return known }
            let wind = SoundFile.wind(of: file, atLeast: least)
            return Task.isCancelled ? nil : Sound(stamp: stamp, wind: wind)
        }
    }

    private let ear = Ear()
    /// A dictation can stand in a list and fill a row on its own page.
    private struct Place: Hashable { let id: UUID, least: Int }
    private var sounds: [Place: Sound] = [:]

    /// The line that this dictation had when it was last on the screen.
    func known(_ id: UUID, atLeast least: Int = ReedLine.short) -> [UInt8]? { sounds[Place(id: id, least: least)]?.wind }

    /// The wind of a dictation's sound, and `nil` when it leaves no line.
    func wind(of id: UUID, in file: URL, atLeast least: Int = ReedLine.short) async -> [UInt8]? {
        let place = Place(id: id, least: least)
        let sound = await ear.hear(file, atLeast: least, unless: sounds[place])
        if !Task.isCancelled { sounds[place] = sound }
        return sound?.wind
    }
}

/// How loud the parts of a kept sound are.
enum SoundFile {
    /// Seconds that are heard of each part of a compressed sound. Unpacking all
    /// of an hour would take many times longer than a glance at a list.
    private static let part = 2.0

    static func wind(of file: URL, atLeast least: Int = ReedLine.short) -> [UInt8]? {
        // What the microphone recorded is a WAV file. What came from the watch,
        // or from a file, may be any other.
        ReedLine.wind(of: file, atLeast: least) ?? unpacked(file, atLeast: least)
    }

    private static func unpacked(_ file: URL, atLeast least: Int) -> [UInt8]? {
        guard !Task.isCancelled,
              let sound = try? AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true) else { return nil }
        let format = sound.processingFormat
        let frames = Int(sound.length)
        let channels = Int(format.channelCount)
        guard frames > 0, format.sampleRate > 0,
              let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 14) else { return nil }

        let reeds = max(least, ReedLine.reeds(in: Double(frames) / format.sampleRate))
        var wind: [UInt8] = []
        for reed in 0..<reeds {
            let start = reed * frames / reeds
            let count = min((reed + 1) * frames / reeds - start, Int(part * format.sampleRate))
            var meter = WindMeter(frames: count, channels: channels, reeds: 1)
            if sound.framePosition != start { sound.framePosition = AVAudioFramePosition(start) }
            var left = count
            while left > 0 {
                guard !Task.isCancelled else { return nil }
                // The length of a compressed sound is a guess: its end may come sooner.
                guard (try? sound.read(into: block, frameCount: AVAudioFrameCount(min(left, 1 << 14)))) != nil,
                      block.frameLength > 0, let samples = block.int16ChannelData?[0] else { break }
                meter.hear(UnsafeBufferPointer(start: samples, count: Int(block.frameLength) * channels))
                left -= Int(block.frameLength)
            }
            wind.append(meter.wind.first ?? 255)
        }
        return wind.allSatisfy { $0 == 255 } ? nil : wind
    }
}
