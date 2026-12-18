import LinkPresentation
import UIKit

/// Supplies plain text directly as an `NSString` to `UIActivityViewController`
/// (avoiding SwiftUI `ShareLink`'s CoreTransferable string bridging issues in
/// third-party share extensions like Telegram) with a clean title in the sheet header.
final class ShareTextItemSource: NSObject, UIActivityItemSource, @unchecked Sendable {
    let text: String
    let title: String

    init(text: String, title: String) {
        self.text = text
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        text
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        text
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        title
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        return metadata
    }
}

/// Presents the native iOS share sheet from the topmost view controller so
/// sharing works smoothly from toolbars, context menus, and Bauspiel sheets alike.
@MainActor
enum ShareSheetPresenter {
    @discardableResult
    static func present(
        items: [Any],
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        guard !items.isEmpty, let presenter = topViewController() else { return false }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in
                onComplete?(completed)
            }
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.maxY - 60,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
        return true
    }

    /// Shares a take using the chosen format, staging clean files on disk when needed.
    @discardableResult
    static func shareTake(
        format: TakeShare.Format,
        text: String,
        recordedAt: Date,
        audioURL: URL?,
        onFailure: (@MainActor (String) -> Void)? = nil,
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        let title = TakeShare.fileBaseName(text: text, recordedAt: recordedAt)
        do {
            let items: [Any]
            switch format {
            case .text:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return false }
                items = [ShareTextItemSource(text: text, title: title)]
            case .textFile:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return false }
                items = [try TakeShare.stageTextFile(text: text, recordedAt: recordedAt)]
            case .audio:
                guard let audioURL else { return false }
                items = [try TakeShare.stageAudioFile(from: audioURL, text: text, recordedAt: recordedAt)]
            case .textFileAndAudio:
                guard let audioURL else { return false }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return false }
                items = try TakeShare.stageTextAndAudioFiles(text: text, audioURL: audioURL, recordedAt: recordedAt)
            }
            return present(items: items, onComplete: onComplete)
        } catch {
            onFailure?(String(localized: "Could not prepare this dictation for sharing."))
            return false
        }
    }

    /// Smart one-tap share for a text string (inline plain text when short,
    /// clean `.txt` file when above the messenger threshold).
    @discardableResult
    static func shareSmartText(
        _ text: String,
        recordedAt: Date = .now,
        onFailure: (@MainActor (String) -> Void)? = nil,
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        shareTake(
            format: TakeShare.recommendedTextFormat(for: text),
            text: text,
            recordedAt: recordedAt,
            audioURL: nil,
            onFailure: onFailure,
            onComplete: onComplete
        )
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let keyWindow = active?.windows.first { $0.isKeyWindow } ?? active?.windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
