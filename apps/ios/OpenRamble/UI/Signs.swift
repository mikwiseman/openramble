import SwiftUI
import UIKit

// Paper typography, state signs and the capture control are shared by the
// app, keyboard, share extension and Live Activity.

extension View {
    /// Sets text in one of Bauspiel's roles: its face, size, tracking and
    /// line height, scaled with Dynamic Type, a weight heavier under Bold Text.
    func typeset(_ role: Bauspiel.Typography.Role) -> some View {
        modifier(Typeset(role: role))
    }

    /// Sets text in Onest's named instance `face` at `size`, scaled with
    /// Dynamic Type as `style` is, for the few places no role fits.
    func onest(_ face: String, size: CGFloat, relativeTo style: Font.TextStyle) -> some View {
        modifier(OnestText(face: face, size: size, style: style))
    }
}

extension Bauspiel.Typography.Role {
    /// Onest's named instance for this role: Medium for labels, Regular for
    /// text, and SemiBold for both under Bold Text.
    func onestFace(boldText: Bool) -> String {
        boldText ? "Onest-SemiBold" : face == .label ? "Onest-Medium" : "Onest-Regular"
    }

    /// The role's font at the size Dynamic Type gives it. Native controls
    /// and timers keep the system face; Onest's missing letters, Greek and
    /// Hebrew among them, come from the system font at the same weight.
    func onestFont(boldText: Bool, dynamicTypeSize: DynamicTypeSize) -> Font {
        guard face != .system else { return .system(textStyle) }
        return OnestType.font(onestFace(boldText: boldText), size: size, relativeTo: textStyle,
                              dynamicTypeSize: dynamicTypeSize)
    }
}

enum OnestType {
    /// Onest `face` at `size`, scaled with Dynamic Type as `style` is.
    static func font(_ face: String, size: CGFloat, relativeTo style: Font.TextStyle,
                     dynamicTypeSize: DynamicTypeSize) -> Font {
        // WidgetKit draws a widget from an archive of its views. Whether a
        // font built from Core Text survives that is not proven, so widgets
        // and Live Activities keep the named face and the system's fallback.
        guard !inWidget else { return .custom(face, size: size, relativeTo: style) }
        return OnestCascade.font(face, size: scaled(size, relativeTo: style, dynamicTypeSize: dynamicTypeSize))
    }

    /// The size `Font.custom(_:size:relativeTo:)` takes: the text style's
    /// own scale, rounded to whole points as SwiftUI does. BauspielTests
    /// holds the two equal at every Dynamic Type size.
    static func scaled(_ size: CGFloat, relativeTo style: Font.TextStyle, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFontMetrics(forTextStyle: uiKit(style)).scaledValue(for: size, compatibleWith: traits).rounded()
    }

    private static func uiKit(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }

    private static let inWidget: Bool = {
        let point = (Bundle.main.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])?["NSExtensionPointIdentifier"]
        return point as? String == "com.apple.widgetkit-extension"
    }()
}

private struct OnestText: ViewModifier {
    let face: String
    let size: CGFloat
    let style: Font.TextStyle
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(OnestType.font(face, size: size, relativeTo: style, dynamicTypeSize: dynamicTypeSize))
    }
}

private struct Typeset: ViewModifier {
    let role: Bauspiel.Typography.Role
    @Environment(\.legibilityWeight) private var weight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        // Wai uses Onest for both reading and labels. Native controls
        // and timers retain their system metrics.
        let font = role.onestFont(boldText: weight == .bold, dynamicTypeSize: dynamicTypeSize)
        let natural = role.size * 1.25
        content
            .font(role.tabular ? font.monospacedDigit() : font)
            .tracking(role.size * role.tracking)
            .lineSpacing(max(0, role.lineHeight - natural))
    }
}

/// The six signs: a fixed meaning each, shape first and colour second.
enum Sign: String {
    /// Your voice starts here.
    case record = "rec"
    /// Press to finish the take.
    case stop
    /// The app hears you.
    case listening = "sky"
    /// The two outside bars settle into dots.
    case writing = "dots"
    /// The words are in place.
    case done
    /// Something stopped. Look here.
    case needsYou = "need"

    /// The asset: its own 16 pt drawing at 18 and under, in one colour when
    /// asked (a template that takes the ink around it).
    func image(size: CGFloat, mono: Bool = false) -> Image {
        let name = "sg-\(rawValue)\(mono ? "-mono" : "")\(size <= 18 ? "-16" : "")"
        // A sign always stands beside its word, so it says nothing itself.
        return Image(decorative: name)
    }
}

/// One sign at a size: the height of its box, as `--s` in the design system.
struct SignView: View {
    let sign: Sign
    var size: CGFloat = 20
    var mono = false

    var body: some View {
        sign.image(size: size, mono: mono)
            .resizable()
            .scaledToFit()
            .frame(height: size)
            .accessibilityHidden(true)
    }
}

/// Reserve the line as soon as the microphone closes. A quick result
/// replaces it before a “Writing” label has a chance to flash.
struct WritingStatus: View {
    let title: String
    @State private var visible = false

    var body: some View {
        HStack(spacing: 8) {
            SignView(sign: .writing, size: 16)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHidden(!visible)
        .opacity(visible ? 1 : 0)
        .task {
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.settle))
            guard !Task.isCancelled else { return }
            visible = true
        }
    }
}

/// Shared by the keyboard, walkthrough and Lock Screen.
struct RecordFace: View {
    let recording: Bool
    var preparing: Bool = false
    var side: CGFloat = Bauspiel.Size.recordFace

    var body: some View {
        ZStack {
            RecordDisc(active: recording, diameter: side).opacity(preparing ? 0.18 : 1)
            if preparing { ProgressView() }
        }
        .accessibilityHidden(true)
    }
}

/// Keep the face in place under Reduce Motion.
struct PaperPress: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(pressed && reduceMotion ? 0.8 : 1)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
    }
}

/// The keyboard also needs the down and up edges to distinguish tap from hold.
struct CapturePress: ButtonStyle {
    var onPress: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PaperPress(pressed: configuration.isPressed))
            .onChange(of: configuration.isPressed) { _, down in onPress?(down) }
    }
}
