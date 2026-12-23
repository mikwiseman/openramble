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
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    ZStack(alignment: .leadingFirstTextBaseline) {
                        // Holds the edge at which the lines begin.
                        time(Take.usualMeta).hidden()
                        time(take.meta)
                    }
                    .fixedSize()
                    Signature(id: take.id, sound: sound, newest: newest)
                        // A continued dictation has more to show.
                        .id(take.duration)
                        .frame(minWidth: LineView.least(), idealWidth: LineView.least(), maxWidth: .infinity)
                        // The reeds stand on the line that the time is written on.
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    flags.fixedSize()
                }
                plain
            }
        } else {
            plain
        }
    }

    private var plain: some View {
        HStack(spacing: 6) {
            time(take.meta)
            flags
        }
    }

    private func time(_ meta: String) -> some View {
        Text(meta)
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.grey)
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
