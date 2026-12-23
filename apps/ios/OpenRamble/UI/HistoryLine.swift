import DictationCore
import SwiftUI

/// The time of a dictation in the list, and beside it the line its voice left.
/// All lines begin at one edge, so the eye can go down them.
///
/// The line is a signature: it shows how something was said, and a tap opens
/// the dictation as anywhere in the row. Where there is no room for one, at the
/// largest text sizes, there is only the time.
struct HistoryLine<Time: View>: View {
    let take: Take
    let sound: URL
    let newest: NewestLine
    /// The time, as it stands in a row without a line.
    @ViewBuilder let time: Time

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ZStack(alignment: .leading) {
                    // Holds the edge at which the lines begin.
                    Text(verbatim: Take.usualMeta)
                        .typeset(Bauspiel.Typography.meta)
                        .hidden()
                    time.fixedSize()
                }
                Signature(id: take.id, sound: sound, newest: newest)
                    .frame(minWidth: LineView.least(), idealWidth: LineView.least(), maxWidth: .infinity)
                    // The reeds stand on the line that the time is written on.
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            }
            time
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
    func lineSound(of take: Take) -> URL? { take.state == .written ? audioURL(for: take) : nil }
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
