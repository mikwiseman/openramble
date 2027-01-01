/// H.264 at the capture size, at an even quality: a screen that stands still
/// costs little, and one that moves gets what it needs.
public enum ScreenVideoQuality: String, CaseIterable, Sendable, Codable {
    case small, sharp, best

    public struct Settings: Equatable, Sendable {
        /// What the encoder aims at, 0 to 1. Where it knows this, it leaves the rate alone.
        public let quality: Double
        /// For an encoder that knows no quality.
        public let bitsPerSecond: Int
        public let framesPerSecond: Int
        public let keyFrameSeconds = 4
        /// The most that AAC takes for one channel at 16 kHz. With more, the whole film fails.
        public let audioBitsPerSecond = 48_000
    }

    public func settings(width: Int, height: Int) -> Settings {
        let (quality, hdRate) = switch self {
        case .small: (0.5, 580_000)
        case .sharp: (0.65, 1_150_000)
        case .best: (0.75, 3_200_000)
        }
        // Scale with the linear size. At 4K the budget doubles. A small
        // display still gets at least two thirds of the 1080p budget.
        let area = Double(max(0, width)) * Double(max(0, height))
        let scale = min(2, max(2.0 / 3, (area / (1920 * 1080)).squareRoot()))
        return Settings(quality: quality, bitsPerSecond: Int((Double(hdRate) * scale).rounded()),
                        framesPerSecond: self == .small ? 15 : 30)
    }

    /// Measured at 1080p on a clip of ordinary work, with the sound, and
    /// rounded: research/screen-video-size-2027-01.
    public var megabytesPerHour: Int {
        switch self {
        case .small: 175
        case .sharp: 380
        case .best: 850
        }
    }
}
