/// H.264 at the capture size. Keep the pixels that draw small letters, and
/// spend more on motion when the person chooses a larger file.
public enum ScreenVideoQuality: String, CaseIterable, Sendable, Codable {
    case small, sharp, best

    public struct Settings: Equatable, Sendable {
        public let bitsPerSecond: Int
        public let framesPerSecond: Int
        public let keyFrameSeconds = 4
        public let audioBitsPerSecond = 64_000
    }

    public func settings(width: Int, height: Int) -> Settings {
        let hdRate = switch self {
        case .small: 580_000
        case .sharp: 1_150_000
        case .best: 3_200_000
        }
        // Scale with the linear size. At 4K the budget doubles. A small
        // display still gets at least two thirds of the 1080p budget.
        let area = Double(max(0, width)) * Double(max(0, height))
        let scale = min(2, max(2.0 / 3, (area / (1920 * 1080)).squareRoot()))
        return Settings(bitsPerSecond: Int((Double(hdRate) * scale).rounded()),
                        framesPerSecond: self == .small ? 15 : 30)
    }

    /// Rounded 1080p work clip estimates, including sound. See
    /// research/screen-video-size-2027-01 for the inputs and limitations.
    public var megabytesPerHour: Int {
        switch self {
        case .small: 230
        case .sharp: 475
        case .best: 1320
        }
    }
}
