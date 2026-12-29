import DictationCore
import Foundation
import ORE

/// The small network that aims a MacBook's three microphones at the person in
/// front of it (`ore_keeper`, weights in `aim-at-me.bin`).
///
/// It only aims and turns nothing down, so a word it does not understand is
/// still in the sound. It needs no taught voice and learns nothing: the place
/// is the usual seat in front of the laptop, which is in the file.
public final class OreKeeper: @unchecked Sendable {
    /// Raw channels in the MacBook's own order, at 16 kHz.
    public static let channels = 3
    /// As long as a take may be that is joined as a whole.
    static let longest = Int(ThreeMicSettings.maxOfflineSeconds) * 16_000

    private let lock = NSLock()
    private let handle: OpaquePointer

    public static func bundledModelURL() -> URL? {
        Bundle.module.url(forResource: "aim-at-me", withExtension: "bin")
    }

    /// Nil when the file is missing or damaged. The take is microphone 1's then.
    public static func openBundled() -> OreKeeper? {
        bundledModelURL().flatMap(OreKeeper.init(url:))
    }

    public init?(url: URL) {
        guard let opened = ore_keeper_open(url.path, Int32(Self.longest)) else { return nil }
        // Legacy weights need an explicit learned place, which this session never supplies.
        guard ore_keeper_has_usual_place(opened) != 0 else {
            ore_keeper_close(opened)
            return nil
        }
        handle = opened
    }

    deinit { ore_keeper_close(handle) }

    /// The sound aimed at the person, as loud as the first live microphone and as long as the
    /// take, with what the network thinks it is. Nil: microphone 1 stays what is read.
    public func aim(_ planar16k: [[Float]]) -> (sound: [Float], signs: AimSigns)? {
        guard planar16k.count == Self.channels, let count = planar16k.first?.count,
              count > 0, count <= Self.longest, planar16k.allSatisfy({ $0.count == count }) else { return nil }
        var aimed = [Float](repeating: 0, count: count)
        var result = ore_keeper_result()
        let status: Int32 = lock.withLock {
            aimed.withUnsafeMutableBufferPointer { out in
                planar16k[0].withUnsafeBufferPointer { one in
                    planar16k[1].withUnsafeBufferPointer { two in
                        planar16k[2].withUnsafeBufferPointer { three in
                            let microphones: [UnsafePointer<Float>?] = [one.baseAddress, two.baseAddress, three.baseAddress]
                            return ore_keeper_run(
                                handle, microphones, Int32(count), nil, ORE_KEEPER_BEAM, out.baseAddress, &result, nil
                            )
                        }
                    }
                }
            }
        }
        let kind = result.kind
        let signs = AimSigns([kind.0, kind.1, kind.2, kind.3, kind.4, result.kept].map(Double.init))
        // Silence out of a sound that had some is a fault, not an answer.
        guard status == Int32(ORE_KEEPER_OK.rawValue), let signs, aimed.allSatisfy(\.isFinite) else { return nil }
        // Match the beam's reference. A dead first microphone would mute a usable beam.
        let wanted = planar16k.lazy.map(Self.loudness).first { $0 > 0 } ?? 0
        let own = Self.loudness(aimed)
        guard own > 0 else { return wanted > 0 ? nil : (aimed, signs) }
        let gain = Float(wanted / own)
        return (aimed.map { $0 * gain }, signs)
    }

    private static func loudness(_ sound: [Float]) -> Double {
        (sound.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, sound.count))).squareRoot()
    }
}

/// Opens the network once, when the person switches it on.
public final class OreKeeperLoader: @unchecked Sendable {
    private let lock = NSLock()
    /// Held while the file is read, so that a take that begins never waits for it.
    private let opening = NSLock()
    private let open: @Sendable () -> OreKeeper?
    private var attempted = false
    private var keeper: OreKeeper?

    public init(open: @escaping @Sendable () -> OreKeeper? = { OreKeeper.openBundled() }) {
        self.open = open
    }

    /// It takes a moment: never on the way to a take that begins.
    @discardableResult
    public func load() -> OreKeeper? {
        opening.withLock {
            if !attempted {
                attempted = true
                let opened = open()
                lock.withLock { keeper = opened }
            }
            return loaded
        }
    }

    /// The network, once it is there.
    public var loaded: OreKeeper? { lock.withLock { keeper } }
}

/// One take, aimed by the network when it is finished or pauses.
final class OreKeeperSession: ThreeMicSession {
    private let keeper: OreKeeper
    private let step: Int

    init?(keeper: OreKeeper, sampleRate: Int, channels: Int) {
        guard channels == OreKeeper.channels, ThreeMicSettings.supportedSampleRates.contains(sampleRate) else { return nil }
        self.keeper = keeper
        step = sampleRate / 16_000
    }

    /// It hears by itself who speaks to the laptop.
    var needsVoiceLockMarks: Bool { false }
    /// It was made for whispers first of all.
    var joinsWhispers: Bool { true }
    /// It needs no marks, so any window of a take will do.
    var joinsPieces: Bool { true }

    func joinOffline(planar: [[Float]], fddt: [Float]?) -> [Float]? {
        joinedWithSigns(planar: planar, fddt: fddt)?.sound
    }

    func joinedWithSigns(planar: [[Float]], fddt _: [Float]?) -> (sound: [Float], signs: AimSigns?)? {
        guard planar.count == OreKeeper.channels,
              let frames = planar.first?.count, frames >= step, frames <= OreKeeper.longest * step,
              planar.allSatisfy({ $0.count == frames }) else { return nil }
        let heard = step == 1 ? planar : planar.map(OreThreeMicJoiner.decimate3x)
        // With a dead or covered microphone the network takes the person for nobody.
        switch ThreeMicBalance.of(heard) {
        case .even: return keeper.aim(heard).map { ($0.sound, $0.signs) }
        case .first: return nil
        case let .instead(other): return (heard[other], nil)
        }
    }

    func enrollQuietOwnerDirection(planar _: [[Float]]) -> Bool { false }
}
