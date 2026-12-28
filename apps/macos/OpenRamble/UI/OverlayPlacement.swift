import Foundation

/// Where the non-activating dictation panel sits on the screen being used.
public enum DictationOverlayPlacement: String, CaseIterable, Identifiable, Sendable {
    case top
    case notch
    case bottom

    public var id: Self { self }

    var title: String { title(language: nil) }

    func title(language: AppLanguage?) -> String {
        switch self {
        case .top: L10n.tr("Top", language: language)
        case .notch: L10n.tr("Notch", language: language)
        case .bottom: L10n.tr("Bottom", language: language)
        }
    }
}

/// Pure geometry for the panel. `visibleFrame` already excludes the menu bar
/// and the visible Dock, so all choices keep the feedback out of system UI.
enum OverlayPlacementPolicy {
    static let edgeInset: CGFloat = 24
    static let notchInset: CGFloat = 6

    static func origin(
        placement: DictationOverlayPlacement,
        visibleFrame: CGRect,
        panelSize: CGSize
    ) -> CGPoint {
        let y: CGFloat
        switch placement {
        case .top:
            y = visibleFrame.maxY - panelSize.height - edgeInset
        case .notch:
            y = visibleFrame.maxY - panelSize.height - notchInset
        case .bottom:
            y = visibleFrame.minY + edgeInset
        }
        return CGPoint(
            x: visibleFrame.midX - panelSize.width / 2,
            y: y
        )
    }
}

@MainActor
protocol OverlayPlacementConfiguring: AnyObject {
    var placement: DictationOverlayPlacement { get set }
}
