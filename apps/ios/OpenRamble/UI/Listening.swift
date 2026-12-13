import SwiftUI

/// Input history in three windows of 200 ms. Heights use the same eight-unit
/// grid as the mark. With Reduce Motion the listening pose remains still.
struct Skyline: Equatable {
    static let pose = [5, 8, 6]
    static let columns = pose.count
    static let window = 4
    static let quiet = Array(repeating: 2, count: columns)

    private(set) var heights: [Int]
    private var risenAt = Array(repeating: -TimeInterval.infinity, count: Skyline.columns)
    let reduceMotion: Bool

    init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
        heights = reduceMotion ? Self.pose : Self.quiet
    }

    /// The newest sample is last. Keep peaks long enough to read them.
    mutating func hear(_ levels: [Float], at now: TimeInterval) {
        guard !reduceMotion else { return }
        for column in 0..<Self.columns {
            let end = levels.count - (Self.columns - 1 - column) * Self.window
            let start = max(0, end - Self.window)
            let peak = end > start ? levels[start..<end].max() ?? 0 : 0
            let target = 2 + Int((min(0.6, max(0, peak - 0.2)) * 10).rounded())
            if target > heights[column] {
                heights[column] = target
                risenAt[column] = now
            } else if now - risenAt[column] >= Bauspiel.Motion.Seconds.skylineHold {
                heights[column] = target
            }
        }
    }
}

/// The brand, the live level and the practice illustration share one grid.
struct VoiceBars: View {
    let heights: [Int]
    let size: CGFloat
    let live: Bool
    var resting = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let unit = size / 8
        HStack(alignment: resting ? .bottom : .center, spacing: unit) {
            ForEach(heights.indices, id: \.self) { column in
                Capsule()
                    .fill(live ? Bauspiel.Palette.live : Bauspiel.Palette.ink)
                    .opacity(resting && column != 1 && contrast != .increased ? 0.46 : 1)
                    .frame(width: unit * 2, height: unit * CGFloat(heights[column]))
            }
        }
        .frame(width: size, height: size)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// Keep the level flat and neutral until input really starts.
struct LiveSkyline: View {
    let levels: [Float]
    var live = true
    var showsLabel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sky = Skyline()

    var body: some View {
        HStack(spacing: 10) {
            VoiceBars(heights: live ? sky.heights : Skyline.quiet, size: 24, live: live)
                .animation(reduceMotion ? nil : Bauspiel.Motion.press, value: sky.heights)
            if live && showsLabel {
                Text("Listening")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
        }
        .onChange(of: reduceMotion, initial: true) { _, reduced in
            sky = Skyline(reduceMotion: reduced)
        }
        .onChange(of: levels) { _, levels in
            guard live else { return }
            sky.hear(levels, at: Date.timeIntervalSinceReferenceDate)
        }
    }
}

/// The words of a take that is still being spoken.
enum LivePage {
    /// Settled words in ink, the ones still being heard in grey.
    static func words(settled: String, tentative: String) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = Bauspiel.Palette.ink
        var heard = AttributedString((settled.isEmpty || tentative.isEmpty ? "" : " ") + tentative)
        heard.foregroundColor = Bauspiel.Palette.secondary
        return kept + heard
    }
}
