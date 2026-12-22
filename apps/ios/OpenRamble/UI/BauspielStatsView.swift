import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

/// Renders the deterministic architectural Bauspiel sculpture generated from
/// strictly numeric dictation stats (`BauspielSculptureLayout`).
struct BauspielSculptureView: View {
    let blocks: [BauspielSculptureLayout.SculptureBlock]

    var body: some View {
        Canvas { context, size in
            let padX: CGFloat = 4
            let padY: CGFloat = 4
            let usableW = max(1, size.width - padX * 2)
            let usableH = max(1, size.height - padY * 2)

            for block in blocks {
                let rect = CGRect(
                    x: padX + CGFloat(block.x) * usableW,
                    y: padY + CGFloat(1.0 - block.y - block.height) * usableH,
                    width: max(2, CGFloat(block.width) * usableW),
                    height: max(2, CGFloat(block.height) * usableH)
                )
                let fill = Self.color(for: block.color)
                let path = Self.path(for: block.shape, in: rect)
                context.fill(path, with: .color(fill))
            }
        }
        .accessibilityHidden(true)
    }

    private static func color(for token: BauspielSculptureLayout.BlockPaletteToken) -> Color {
        switch token {
        case .cobalt: Color(red: 0.14, green: 0.34, blue: 0.72)
        case .vermilion: Color(red: 0.86, green: 0.24, blue: 0.17)
        case .ochre: Color(red: 0.90, green: 0.68, blue: 0.19)
        case .forest: Color(red: 0.16, green: 0.48, blue: 0.33)
        case .ink: Color(red: 0.11, green: 0.12, blue: 0.14)
        case .cream: Color(red: 0.91, green: 0.89, blue: 0.84)
        }
    }

    private static func path(for shape: BauspielSculptureLayout.BlockShape, in rect: CGRect) -> Path {
        switch shape {
        case .rectangle, .square, .pillar:
            return Path(roundedRect: rect, cornerRadius: min(4, rect.height * 0.18), style: .continuous)
        case .arch:
            var path = Path()
            let radius = min(rect.width / 2, rect.height)
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.addArc(
                center: CGPoint(x: rect.midX, y: rect.minY + radius),
                radius: radius,
                startAngle: .degrees(180),
                endAngle: .degrees(0),
                clockwise: false
            )
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
            return path
        case .triangle:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// Shareable Bauspiel architectural stats card. Contains strictly numeric metrics
/// and zero transcript text.
struct BauspielStatsCardView: View {
    let snapshot: RambleStatsSnapshot
    let now: Date

    init(snapshot: RambleStatsSnapshot, now: Date = .now) {
        self.snapshot = snapshot
        self.now = now
    }

    private var blocks: [BauspielSculptureLayout.SculptureBlock] {
        BauspielSculptureLayout.generate(from: snapshot)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Ramble")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.35, green: 0.37, blue: 0.41))
                Spacer()
                Text("Written on this \(DeviceName.current)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(red: 0.35, green: 0.37, blue: 0.41))
            }

            BauspielSculptureView(blocks: blocks)
                .frame(height: 164)
                .padding(.vertical, 4)

            HStack(alignment: .firstTextBaseline, spacing: 24) {
                statMetric(
                    value: snapshot.totalWords.formatted(.number),
                    label: "Words"
                )
                statMetric(
                    value: max(0, snapshot.speedMultiplierVsTyping).formatted(.number.precision(.fractionLength(1))) + "×",
                    label: "Compared with typing"
                )
            }

            HStack(alignment: .firstTextBaseline, spacing: 24) {
                statMetric(
                    value: Int(snapshot.minutesReclaimed.rounded()).formatted(),
                    label: "Minutes saved"
                )
                statMetric(
                    value: snapshot.currentDailyStreak(asOf: now).formatted(),
                    label: "Days in a row"
                )
                statMetric(
                    value: Int(snapshot.averageWPM.rounded()).formatted(),
                    label: "Words a minute"
                )
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(Color(red: 0.98, green: 0.98, blue: 0.97))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(red: 0.85, green: 0.87, blue: 0.89), lineWidth: 1)
        }
    }

    private func statMetric(value: String, label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
            Text(label)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Color(red: 0.38, green: 0.40, blue: 0.44))
        }
    }
}

/// Renders `BauspielStatsCardView` to a crisp local PNG via SwiftUI `ImageRenderer`.
@MainActor
enum BauspielStatsCardRenderer {
    static func renderPNG(snapshot: RambleStatsSnapshot, scale: CGFloat = 3.0) -> Data? {
        let renderer = ImageRenderer(content: BauspielStatsCardView(snapshot: snapshot))
        renderer.scale = scale
        return renderer.uiImage?.pngData()
    }

    static func stageSharePNG(snapshot: RambleStatsSnapshot) -> URL? {
        guard let data = renderPNG(snapshot: snapshot) else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "OpenRambleStats", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Ramble-Pulse.png")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }
}

/// The numbers in Settings, with a button that shares them as a picture.
struct BauspielStatsSectionCard: View {
    let snapshot: RambleStatsSnapshot
    let onShare: () -> Void
    let onReset: () -> Void
    @State private var confirmsReset = false

    private var facts: [String] {
        [
            (String(localized: "Words a minute"), Int(snapshot.averageWPM.rounded())),
            (String(localized: "Minutes saved"), Int(snapshot.minutesReclaimed.rounded())),
            (String(localized: "Days in a row"), snapshot.currentDailyStreak(asOf: .now)),
        ].map { "\($0): \($1.formatted())" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                BauspielSculptureView(blocks: BauspielSculptureLayout.generate(from: snapshot, maxBlocks: 10))
                    .frame(width: 72, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(snapshot.totalWords) words")
                        .typeset(Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .monospacedDigit()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(facts, id: \.self) { Text(verbatim: $0) }
                    }
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button(action: onShare) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .typeset(Bauspiel.Typography.smallLabel)
                }
                .buttonStyle(.soft)
                .disabled(snapshot.totalTakes == 0)

                if snapshot.totalTakes > 0 {
                    Button("Reset") { confirmsReset = true }
                        .buttonStyle(.quiet)
                        .confirmationDialog("Reset your numbers?", isPresented: $confirmsReset, titleVisibility: .visible) {
                            Button("Reset", role: .destructive, action: onReset)
                        } message: {
                            Text("Only the counts go. Your dictations stay.")
                        }
                }
            }
        }
        .padding(.vertical, 6)
    }
}
