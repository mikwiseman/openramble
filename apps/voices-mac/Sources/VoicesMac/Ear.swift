import Foundation

/// How the sound of an ear is made: whole 24 bit samples, channels side by side.
public struct Shape: Equatable, Sendable {
    public var rate: Int
    public var channels: Int
    /// So many dB are added to what is measured: the three microphones of a
    /// MacBook are that much quieter than the sound it usually gives.
    public var lift: Double

    public init(rate: Int, channels: Int, lift: Double) {
        (self.rate, self.channels, self.lift) = (rate, channels, lift)
    }
}

public enum EarTrouble: String, Error {
    /// The names a browser has for the same.
    case notAllowed = "NotAllowedError"
    case notFound = "NotFoundError"
    case broken = "NotReadableError"
}

@MainActor
public protocol Ear: AnyObject {
    /// Begins to listen. `hear` gets whole frames in their order, from any
    /// thread, and when the first of them was heard: seconds by the Mac's own
    /// clock. `lost` is called once when the microphone goes away by itself.
    func open(hear: @escaping @Sendable (Data, Double) -> Void, lost: @escaping @MainActor () -> Void) async throws -> Shape
    func close()
}

/// Whether every piece of sound begins where the one before it ended. A Mac that
/// is too busy leaves some out and says nothing, and then words are missing and the film
/// no longer fits.
struct Row {
    private var next: Double?

    /// `place` counts the samples since the microphone began, as Core Audio does.
    mutating func follows(at place: Double, frames: Int) -> Bool {
        defer { next = place + Double(frames) }
        return next.map { abs($0 - place) < 1 } ?? true
    }
}

/// Samples between -1 and 1, one list for each channel, as 24 bit whole numbers side by side.
public func packed(_ channels: [[Float]]) -> Data {
    let frames = channels.map(\.count).min() ?? 0
    var bytes = Data(capacity: frames * channels.count * 3)
    for frame in 0 ..< frames {
        for channel in channels {
            let whole = Int32(max(-8_388_608, min(8_388_607, (channel[frame] * 8_388_608).rounded())))
            bytes.append(UInt8(truncatingIfNeeded: whole))
            bytes.append(UInt8(truncatingIfNeeded: whole >> 8))
            bytes.append(UInt8(truncatingIfNeeded: whole >> 16))
        }
    }
    return bytes
}
