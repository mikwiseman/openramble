import DictationCore
import SwiftUI

/// What stands over the words of a dictation in the list: when it was said and
/// for how long, the line its voice left, and how many flags it has. All lines
/// begin at one edge, so the eye can go down them.
///
/// The line is a signature: it shows how something was said, and a tap opens
/// the dictation as anywhere in the row. Without a sound, and at the largest
/// text sizes, where there is no room for one, there is no line.
struct HistoryLine: View {
    let take: Take
    /// What the line is measured from.
    let sound: URL?
    let newest: NewestLine

    var body: some View {
        if let sound {
            TimeAndLine(least: LineView.least()) {
                // Holds the edge at which the lines begin.
                time(Take.usualMeta).hidden()
                time(take.meta)
                Signature(id: take.id, sound: sound, newest: newest)
                    // A continued dictation has more to show.
                    .id(take.duration)
                flags
            }
        } else {
            HStack(spacing: 6) {
                time(take.meta)
                flags
            }
        }
    }

    private func time(_ meta: String) -> some View {
        let _ = Drawn.count("time")
        return Text(meta)
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.secondary)
    }

    @ViewBuilder private var flags: some View {
        if let count = take.momentFlags?.count, count > 0 {
            HStack(spacing: 2) {
                Image(systemName: "flag.fill")
                    .font(.caption2)
                Text(verbatim: count.formatted())
                    .typeset(Bauspiel.Typography.meta)
            }
            .foregroundStyle(Bauspiel.Palette.ink)
        }
    }
}

/// Sets a time, its line and its flags in a row, or without the line where
/// there is no room for one.
///
/// `ViewThatFits` sets both ways to know which one fits, and once more when the
/// line arrives. That was a fifth of what a row of the list takes.
private struct TimeAndLine: Layout {
    /// The shortest line.
    let least: CGFloat
    /// Beside the line, and between a time and flags without one.
    private let gap: CGFloat = 12, plainGap: CGFloat = 6

    /// Of the parts as wide as they like to be.
    struct Parts {
        /// Where the line begins.
        var edge: CGFloat = 0
        var time = CGSize.zero, flags: CGSize?
        /// From their upper edge to the line they are written on.
        var timeBase: CGFloat = 0, flagsBase: CGFloat = 0
        var line: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Parts {
        let usual = subviews[0].dimensions(in: .unspecified), time = subviews[1].dimensions(in: .unspecified)
        var parts = Parts(
            edge: max(usual.width, time.width), time: CGSize(width: time.width, height: time.height),
            timeBase: time[VerticalAlignment.firstTextBaseline], line: subviews[2].sizeThatFits(.unspecified).height
        )
        if subviews.count > 3 {
            let flags = subviews[3].dimensions(in: .unspecified)
            parts.flags = CGSize(width: flags.width, height: flags.height)
            parts.flagsBase = flags[VerticalAlignment.firstTextBaseline]
        }
        return parts
    }

    private func needed(_ parts: Parts) -> CGFloat {
        parts.edge + gap + least + (parts.flags.map { gap + $0.width } ?? 0)
    }

    /// What stands over the line that the words are written on, and under it.
    /// The reeds stand on that line too.
    private func heights(_ parts: Parts) -> (over: CGFloat, under: CGFloat) {
        let flags = parts.flags?.height ?? 0
        return (
            max(parts.timeBase, parts.flagsBase, parts.line - 1),
            max(parts.time.height - parts.timeBase, flags - parts.flagsBase, 1)
        )
    }

    /// The room for a time without a line.
    private func plain(_ width: CGFloat, _ parts: Parts) -> ProposedViewSize {
        ProposedViewSize(width: max(0, width - (parts.flags.map { plainGap + $0.width } ?? 0)), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache parts: inout Parts) -> CGSize {
        let width = proposal.width ?? needed(parts)
        if needed(parts) <= width {
            let heights = heights(parts)
            return CGSize(width: width, height: heights.over + heights.under)
        }
        let time = subviews[1].sizeThatFits(plain(width, parts))
        return CGSize(
            width: time.width + (parts.flags.map { plainGap + $0.width } ?? 0),
            height: max(time.height, parts.flags?.height ?? 0)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache parts: inout Parts) {
        let width = proposal.width ?? bounds.width
        guard needed(parts) <= width else {
            let room = plain(width, parts), time = subviews[1].sizeThatFits(room)
            subviews[0].place(at: bounds.origin, proposal: .zero)
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: room)
            // Too narrow for a reed, and it knows that it need not grow.
            subviews[2].place(at: bounds.origin, proposal: ProposedViewSize(width: 1, height: parts.line))
            if parts.flags != nil {
                subviews[3].place(
                    at: CGPoint(x: bounds.minX + time.width + plainGap, y: bounds.midY), anchor: .leading, proposal: .unspecified
                )
            }
            return
        }
        let base = bounds.minY + heights(parts).over, start = parts.edge + gap
        let end = width - (parts.flags.map { gap + $0.width } ?? 0)
        for time in subviews[0...1] {
            time.place(at: CGPoint(x: bounds.minX, y: base - parts.timeBase), proposal: .unspecified)
        }
        subviews[2].place(
            at: CGPoint(x: bounds.minX + start, y: base + 1 - parts.line),
            proposal: ProposedViewSize(width: end - start, height: parts.line)
        )
        if parts.flags != nil {
            subviews[3].place(at: CGPoint(x: bounds.minX + end + gap, y: base - parts.flagsBase), proposal: .unspecified)
        }
    }
}

extension Take {
    /// The longest usual time: "22:58 · 58 sec", or "10:58 PM · 58 sec". A
    /// longer one moves its line.
    static var usualMeta: String {
        let evening = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 22, minute: 58))
        return Take(recordedAt: evening ?? .now, duration: 58, state: .written).meta
    }
}

extension TakeStore {
    /// The sound a dictation's line is measured from: only what was written and
    /// still has its sound leaves one.
    func lineSound(of take: Take) -> URL? { take.hasWords ? audioURL(for: take) : nil }
}

/// The line itself. That of a dictation that has just ended grows when it is
/// seen for the first time.
private struct Signature: View {
    let id: Take.ID
    let sound: URL
    let newest: NewestLine
    @State private var isNew = false

    var body: some View {
        LineSignature(id: id, file: sound, isNew: isNew)
            .onAppear { if newest.claim(id) { isNew = true } }
    }
}

/// Which line has not been seen yet: that of the dictation that ended last,
/// until its row shows it. Scrolling back to it does not make it grow again.
@MainActor
final class NewestLine {
    private var id: Take.ID?

    /// This dictation has just ended.
    func expect(_ id: Take.ID) { self.id = id }

    /// True once for the dictation that was expected.
    func claim(_ id: Take.ID) -> Bool {
        guard self.id == id else { return false }
        self.id = nil
        return true
    }
}
