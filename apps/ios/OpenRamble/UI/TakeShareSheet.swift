import SwiftUI

/// What `TakeShareSheet` needs to share one take cleanly.
struct TakeShareItem: Identifiable, Equatable {
    let id: Take.ID
    let text: String
    let recordedAt: Date
    let duration: TimeInterval
    let audioURL: URL?

    var hasWords: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Bauspiel share sheet for a take: puts the safest format first (inline text
/// for short takes, a clean `.txt` file for long takes that messengers like
/// Telegram drop as plain text), alongside audio and combined export.
struct TakeShareSheet: View {
    let item: TakeShareItem
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    private var isLong: Bool { TakeShare.isLongText(item.text) }
    private var formats: [TakeShare.Format] {
        TakeShare.availableFormats(hasText: item.hasWords, hasAudio: item.audioURL != nil, text: item.text)
    }
    private var baseName: String {
        TakeShare.fileBaseName(text: item.text, recordedAt: item.recordedAt)
    }
    private var textBytes: Int64 { Int64(item.text.utf8.count) }
    private var audioBytes: Int64? { item.audioURL.flatMap(TakeShare.fileSize(at:)) }
    private var audioExt: String {
        guard let ext = item.audioURL?.pathExtension, !ext.isEmpty else { return "wav" }
        return ext.lowercased()
    }

    private var defaultDetent: PresentationDetent {
        if isLong, item.audioURL != nil {
            return .fraction(0.62)
        }
        return .medium
    }

    var body: some View {
        // Each of them goes through the whole text.
        let facts = self.facts, isLong = self.isLong
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !facts.isEmpty {
                        Text(facts)
                            .typeset(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                    }

                    if isLong {
                        Text("For long messages, share a .txt file to keep the full text.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Bauspiel.Palette.well,
                                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                            )
                    }

                    VStack(spacing: 8) {
                        ForEach(Array(formats.enumerated()), id: \.element.id) { index, format in
                            ShareFormatBlock(
                                title: title(for: format),
                                subtitle: subtitle(for: format),
                                icon: icon(for: format),
                                primary: index == 0
                            ) {
                                share(format)
                            }
                        }
                    }

                    if let errorMessage {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            SignView(sign: .needsYou, size: 16)
                            Text(errorMessage)
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, TakeView.margin)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Share")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", image: "il-check") }
                }
            }
        }
        .tint(Bauspiel.Palette.ink)
        .announces(errorMessage)
        .presentationDetents([defaultDetent, .large])
    }

    private var facts: String {
        var parts: [String] = []
        if item.hasWords {
            parts.append(String(localized: "\(Dictation.wordCount(item.text)) words"))
            if isLong {
                parts.append(String(localized: "\(item.text.utf16.count) characters"))
            }
        }
        let length = Take.length(item.duration)
        if !length.isEmpty {
            parts.append(length)
        }
        return parts.dotted
    }

    private func title(for format: TakeShare.Format) -> String {
        switch format {
        case .text:
            isLong ? String(localized: "Plain text") : String(localized: "Text")
        case .textFile:
            String(localized: "Text file")
        case .audio:
            String(localized: "Audio")
        case .textFileAndAudio:
            String(localized: "Text file & audio")
        }
    }

    private func subtitle(for format: TakeShare.Format) -> String {
        switch format {
        case .text:
            if isLong {
                return String(localized: "\(item.text.utf16.count) characters inline")
            }
            let count = String(localized: "\(Dictation.wordCount(item.text)) words")
            return String(localized: "\(count) · ready to send")
        case .textFile:
            return ["\(baseName).txt", TakeShare.byteSizeText(textBytes)].dotted
        case .audio:
            var parts: [String] = []
            let length = Take.length(item.duration)
            if !length.isEmpty { parts.append(length) }
            if let audioBytes { parts.append(TakeShare.byteSizeText(audioBytes)) }
            return parts.isEmpty ? "\(baseName).\(audioExt)" : parts.dotted
        case .textFileAndAudio:
            return String(localized: "2 files · .txt and .\(audioExt)")
        }
    }

    private func icon(for format: TakeShare.Format) -> String {
        switch format {
        case .text: "il-share"
        case .textFile: "il-file"
        case .audio: "il-voice"
        case .textFileAndAudio: "il-export"
        }
    }

    private func share(_ format: TakeShare.Format) {
        errorMessage = nil
        let presented = ShareSheetPresenter.shareTake(
            format: format,
            text: item.text,
            recordedAt: item.recordedAt,
            audioURL: item.audioURL,
            onFailure: { message in
                errorMessage = message
            },
            onComplete: { completed in
                if completed {
                    dismiss()
                }
            }
        )
        if !presented && errorMessage == nil {
            errorMessage = String(localized: "Could not open the share sheet.")
        }
    }
}

/// One tactile Bauspiel block in the share sheet: ink for the recommended
/// action, soft for every other format.
private struct ShareFormatBlock: View {
    let title: String
    let subtitle: String
    let icon: String
    let primary: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ToolImage(name: icon)
                    .foregroundStyle(primary ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(primary ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                    Text(subtitle)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(primary ? Bauspiel.Palette.onInk.opacity(0.75) : Bauspiel.Palette.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image("ic-forward-16")
                    .flipsForRightToLeftLayoutDirection(true)
                    .foregroundStyle(primary ? Bauspiel.Palette.onInk.opacity(0.75) : Bauspiel.Palette.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56, alignment: .leading)
        }
        .buttonStyle(ShareRowBlockStyle(primary: primary))
        .accessibilityElement(children: .combine)
    }
}

private struct ShareRowBlockStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        let fill: Color = if primary {
            configuration.isPressed ? Bauspiel.Palette.ink3 : Bauspiel.Palette.ink
        } else {
            configuration.isPressed ? Bauspiel.Palette.wellHi : Bauspiel.Palette.well
        }
        configuration.label
            .background(fill, in: shape)
            .overlay {
                if !primary, contrast == .increased {
                    shape.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            .contentShape(shape)
            .offset(y: configuration.isPressed && !reduceMotion ? Bauspiel.Motion.flatTravel : 0)
            .animation(configuration.isPressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: configuration.isPressed)
    }
}
