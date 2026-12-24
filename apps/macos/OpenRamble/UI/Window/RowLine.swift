import DictationCore
import SwiftUI

/// The small line of reeds in a row of the list: how it was said, and by its
/// length how long. It is measured when its row comes onto the screen, away
/// from the thread that draws. Its room is there from the start, so nothing
/// moves when it arrives.
struct RowLine: View {
    static let height: CGFloat = 18
    /// Points between two reeds.
    static let gap = 3.4

    let item: LibraryItem
    var state: AppState
    /// What came while this row is on the screen.
    @State private var measured: [UInt8]?

    /// The width of the reeds. Longer is wider, though not in step, and an hour
    /// still leaves room for the time and the app.
    static func room(for seconds: Double) -> Double {
        let reeds = (Double(ReedLine.reeds(in: seconds)) * 0.36).rounded()
        return gap * min(32, max(Double(ReedLine.short), reeds))
    }

    var body: some View {
        let wind = measured ?? VoiceWinds.shared.known(item.id)
        ZStack(alignment: .leading) {
            Color.clear
            if let wind {
                LineView(
                    wind: wind, height: Self.height, gap: Self.gap, grows: item.isJustMade, fadesIn: measured != nil
                )
            }
        }
        .frame(maxWidth: Self.room(for: item.seconds ?? 0) + LineView.reach(Self.height))
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: item.soundName) {
            guard let voice = item.voice(in: state), let found = await VoiceWinds.shared.wind(of: voice),
                  !Task.isCancelled, found != wind
            else { return }
            measured = found
        }
    }
}

extension LibraryItem {
    var seconds: Double? {
        switch self {
        case let .dictation(entry): RowWords.length(entry.durationSeconds)
        case let .recording(recording): recording.duration
        }
    }

    /// It came a moment ago, so its line grows in front of the person.
    var isJustMade: Bool {
        guard case let .dictation(entry) = self else { return false }
        return entry.isJustMade
    }

    /// Another name is another sound.
    fileprivate var soundName: String? {
        switch self {
        case let .dictation(entry): entry.audioFileName
        case let .recording(recording): recording.id.uuidString
        }
    }

    /// Its sound, or `nil` where none was kept. This asks the disk.
    @MainActor
    fileprivate func voice(in state: AppState) -> SaidVoice? {
        let voice = switch self {
        case let .dictation(entry):
            SaidVoice(id: entry.id, sound: state.historyAudioURL(for: entry), seconds: entry.durationSeconds ?? 0)
        case let .recording(recording):
            SaidVoice(
                id: recording.id, sound: state.recordingAudioURL(recording.id),
                peaks: state.recordingPeaksURL(recording.id), seconds: recording.duration
            )
        }
        return voice.sound == nil && voice.peaks == nil ? nil : voice
    }
}

extension HistoryEntry {
    var isJustMade: Bool { abs((continuedAt ?? date).timeIntervalSinceNow) < 4 }

    /// Voice Lock heard only somebody else, or missed its own person.
    var isLeftOutWhole: Bool { text.isEmpty && voiceLockDeviceKey != nil && isUnfinished != true }

    /// What stands where the words would be when the take has none.
    var wordlessTitle: String {
        if isUnfinished == true { return L10n.mac("Not written down yet") }
        return voiceLockDeviceKey == nil ? L10n.tr("Nothing recognized") : L10n.tr("Your voice wasn’t heard")
    }
}
