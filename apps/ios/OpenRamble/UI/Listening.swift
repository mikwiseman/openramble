import SwiftUI

// What the app shows while it listens: the skyline the voice builds, and the
// words as they are heard. Shared with the dictation keyboard, which listens
// too.

/// The listening sign while you speak: five columns of red blocks, the newest
/// fifth of a second on the right. Silence is one flat row; a block that
/// appears stays at least `Seconds.skylineHold`; under Reduce Motion a column
/// changes at most once every `Seconds.skylineStep`.
struct Skyline: Equatable {
    static let columns = 5
    static let rows = 5
    /// Samples (at twenty a second) behind each column: a fifth of a second.
    static let window = 4

    private(set) var heights = Array(repeating: 1, count: Skyline.columns)
    private var risenAt = Array(repeating: -TimeInterval.infinity, count: Skyline.columns)
    private var steppedAt = -TimeInterval.infinity
    let reduceMotion: Bool

    init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
    }

    /// `levels` is the voice's loudness, 0 to 1, newest last.
    mutating func hear(_ levels: [Float], at now: TimeInterval) {
        if reduceMotion {
            guard now - steppedAt >= Bauspiel.Motion.Seconds.skylineStep else { return }
        }
        let targets = Self.targets(levels)
        var changed = false
        for column in 0..<Self.columns {
            let target = targets[column]
            if target > heights[column] {
                heights[column] = target
                risenAt[column] = now
                changed = true
            } else if target < heights[column],
                      reduceMotion || now - risenAt[column] >= Bauspiel.Motion.Seconds.skylineHold {
                heights[column] = target
                changed = true
            }
        }
        if changed { steppedAt = now }
    }

    /// The height each column's window of samples asks for: room noise stays
    /// at one block, a raised voice reaches the top.
    static func targets(_ levels: [Float]) -> [Int] {
        (0..<columns).map { column in
            let end = levels.count - (columns - 1 - column) * window
            let start = max(0, end - window)
            guard end > start else { return 1 }
            let loudest = levels[start..<end].max() ?? 0
            let reach = (Double(loudest) - 0.2) / 0.6
            return 1 + min(rows - 1, max(0, Int((reach * Double(rows - 1)).rounded())))
        }
    }
}

/// The listening sign while you speak: five columns of red blocks that the
/// voice builds. Before the microphone is live the row is soft.
struct LiveSkyline: View {
    let levels: [Float]
    var live = true
    /// A block's width.
    var unit: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sky = Skyline()

    var body: some View {
        let blockHeight = unit * 0.55
        HStack(alignment: .bottom, spacing: unit * 0.28) {
            ForEach(0..<Skyline.columns, id: \.self) { column in
                VStack(spacing: unit * 0.2) {
                    ForEach(0..<sky.heights[column], id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(live ? Bauspiel.Palette.red : Bauspiel.Palette.soft3)
                            .frame(width: unit, height: blockHeight)
                    }
                }
            }
        }
        .frame(height: unit * 4.2, alignment: .bottom)
        // A voice in time, not text: the newest sound is on the right in
        // Hebrew too.
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { sky = Skyline(reduceMotion: reduceMotion) }
        .onChange(of: reduceMotion) { _, reduce in sky = Skyline(reduceMotion: reduce) }
        .onChange(of: levels) { _, levels in
            guard live else { return }
            sky.hear(levels, at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }
}

/// The words of a take that is still being spoken.
enum LivePage {
    /// Settled words in ink, the ones still being heard in grey.
    static func words(settled: String, tentative: String) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = Bauspiel.Palette.ink
        var heard = AttributedString((settled.isEmpty || tentative.isEmpty ? "" : " ") + tentative)
        heard.foregroundColor = Bauspiel.Palette.grey
        return kept + heard
    }
}
