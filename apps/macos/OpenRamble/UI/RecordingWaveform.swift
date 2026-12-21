import SwiftUI

enum RecordingWaveformLayout {
    static func barHeight(sample: Float, maximum: CGFloat) -> CGFloat {
        let normalized = CGFloat(min(1, max(0, sample)))
        return 1 + (maximum - 1) * sqrt(normalized)
    }

    /// Oldest bars fade, the newest is fully opaque: the ramp gives the
    /// rolling signal a direction without animating anything of its own.
    static func barOpacity(index: Int, count: Int) -> Double {
        guard count > 1 else { return 1 }
        return 0.35 + 0.65 * Double(index + 1) / Double(count)
    }

    /// Maps normalized `[0, 1]` Moment Flag positions onto horizontal canvas points.
    static func markerXPositions(normalizedPositions: [Double], width: CGFloat) -> [CGFloat] {
        guard width > 0 else { return [] }
        return normalizedPositions.map { position in
            let clamped = min(1, max(0, CGFloat(position)))
            return clamped * width
        }
    }
}

/// A rolling acoustic view of the microphone signal. Samples are drawn directly:
/// no decorative loop or fake motion that could imply sound the microphone did
/// not receive. Subtle edge tapering seats the wave harmoniously inside curved
/// glass capsules.
struct RecordingWaveform: View {
    let samples: [Float]
    let color: Color
    var height: CGFloat = 32
    /// Normalized `[0, 1]` Moment Flag positions rendered as crisp red Bauspiel pins.
    var flagPositions: [Double] = []

    var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty, size.width > 0, size.height > 0 else { return }

            let spacing: CGFloat = 2.5
            let availableWidth = max(0, size.width - spacing * CGFloat(samples.count - 1))
            let barWidth = max(1.5, availableWidth / CGFloat(samples.count))
            let step = barWidth + spacing
            let restingDot = min(barWidth, max(2.2, size.height * 0.14))

            for (index, sample) in samples.enumerated() {
                let rawHeight = RecordingWaveformLayout.barHeight(
                    sample: sample,
                    maximum: size.height
                )
                let tapered = rawHeight * edgeWindow(index: index, count: samples.count)
                let barHeight = max(restingDot, tapered)
                let rect = CGRect(
                    x: CGFloat(index) * step,
                    y: (size.height - barHeight) / 2,
                    width: barWidth,
                    height: barHeight
                )
                let baseOpacity = RecordingWaveformLayout.barOpacity(index: index, count: samples.count)
                // Quiet floor stays whisper-soft; active voice syllables bloom crisply.
                let energyBoost = sample > 0.02 ? 1.0 : 0.62
                context.fill(
                    Path(roundedRect: rect, cornerRadius: min(barWidth, barHeight) / 2),
                    with: .color(color.opacity(baseOpacity * energyBoost))
                )
            }

            if !flagPositions.isEmpty {
                let xs = RecordingWaveformLayout.markerXPositions(
                    normalizedPositions: flagPositions,
                    width: size.width
                )
                for rawX in xs {
                    let x = min(max(2, rawX), max(2, size.width - 2))
                    var stem = Path()
                    stem.move(to: CGPoint(x: x, y: 2))
                    stem.addLine(to: CGPoint(x: x, y: size.height - 2))
                    context.stroke(stem, with: .color(Bauspiel.Palette.live), lineWidth: 1.5)
                    let cap = CGRect(x: x - 2.5, y: 1, width: 5, height: 5)
                    context.fill(Path(ellipseIn: cap), with: .color(Bauspiel.Palette.live))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    /// Gently frames the outermost two bars so tall peaks never crowd a capsule's curve.
    private func edgeWindow(index: Int, count: Int) -> CGFloat {
        guard count >= 6 else { return 1 }
        let edgeDistance = min(index, count - 1 - index)
        switch edgeDistance {
        case 0: return 0.68
        case 1: return 0.86
        default: return 1.0
        }
    }
}
