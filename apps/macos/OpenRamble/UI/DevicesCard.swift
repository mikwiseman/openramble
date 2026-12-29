import DictationCore
import RambleDevices
import SwiftUI

/// The person's own devices, which keep one dictionary and one set of numbers.
/// Adding one takes three steps in this card: choose it, compare six digits, done.
struct DevicesCard: View {
    let view: DevicesView
    let isRefused: Bool
    let tell: (DeviceEvent) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BlockSection(L10n.tr("Your devices")) {
            if let asking = view.asking {
                question(asking)
            } else {
                invitation
                ForEach(view.adding ? view.nearby : view.devices) { device in
                    BlockDivider(inset: BlockDivider.words)
                    row(device)
                }
            }
            if let problem {
                BlockDivider(inset: 0)
                trouble(problem)
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: view)
        .onChange(of: view.asking) { _, asking in
            if let asking { AccessibilityNotification.Announcement(Self.words(asking)).post() }
        }
        .onChange(of: problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }

    /// What this is for, and the way in and out of adding a device.
    private var invitation: some View {
        HStack(spacing: 12) {
            if view.adding {
                SetupStateBadge(glyph: .working)
            } else {
                RowIconBadge(symbol: "arrow.triangle.2.circlepath")
            }
            Text(view.adding ? L10n.tr("Open Ramble on the other device and choose “%@” in its settings too. Both have to be on the same network.", L10n.tr("Add a device"))
                : L10n.tr("Your dictionary and your word count stay the same on all of them, over your own network, without the internet."))
                .font(.detail)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(view.adding ? L10n.tr("Cancel") : L10n.tr("Add a device")) { tell(.adding(!view.adding)) }
                .buttonStyle(SoftButtonStyle())
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func row(_ device: DevicesView.Device) -> some View {
        // Every minute, so that "a minute ago" stays true.
        TimelineView(.everyMinute) { _ in
            BlockRow(
                title: device.name,
                detail: device.lastSynced.map { L10n.tr("Last synced: %@", Self.moment($0)) },
                symbol: ["iphone", "ipad", "android"].contains(device.kind) ? "iphone" : "laptopcomputer"
            ) {
                let label = view.adding ? L10n.tr("Connect") : L10n.tr("Forget")
                Group {
                    if view.adding {
                        Button(label) { tell(.add(id: device.id)) }.buttonStyle(InkButtonStyle())
                    } else {
                        Button(label) { tell(.forget(id: device.id)) }.buttonStyle(SoftButtonStyle())
                    }
                }
                .accessibilityLabel("\(label): \(device.name)")
            }
        }
    }

    private static func words(_ asking: DevicesView.Asking) -> String {
        asking.waits
            ? L10n.tr("Now answer on %@.", isolated(asking.name))
            : L10n.tr("Does %@ show the same number?", isolated(asking.name))
    }

    /// Six digits, the same on both screens, and the one question about them.
    private func question(_ asking: DevicesView.Asking) -> some View {
        VStack(spacing: 14) {
            Text(Self.words(asking))
                .bauspiel(Bauspiel.Typography.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: Self.spaced(asking.digits))
                .bauspiel(Bauspiel.Typography.display)
                .monospacedDigit()
                .textSelection(.enabled)
                // One digit after another, not "four hundred and eighty-two thousand".
                .accessibilityLabel(asking.digits.map(String.init).joined(separator: " "))
            if !asking.waits {
                HStack(spacing: 10) {
                    Button(L10n.tr("No")) { tell(.compared(same: false)) }.buttonStyle(SoftButtonStyle())
                    Button(L10n.tr("Yes, the same")) { tell(.compared(same: true)) }.buttonStyle(InkButtonStyle())
                }
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 24)
    }

    private var problem: String? {
        if isRefused, view.adding || !view.devices.isEmpty {
            return L10n.tr("Allow Ramble to use your local network in Settings.")
        }
        return switch view.problem {
        case .noNetwork: L10n.tr("Ramble can’t see your network. Connect both devices to the same Wi-Fi and try again.")
        case .differed: L10n.tr("The numbers were not the same, so nothing was shared. Try again.")
        case .needsUpdate: L10n.tr("Update Ramble on both devices, then try again.")
        case .lost: L10n.tr("The connection was lost. Try again.")
        case nil: nil
        }
    }

    private func trouble(_ words: String) -> some View {
        HStack(spacing: 12) {
            SetupStateBadge(glyph: .attention)
            Text(words)
                .bauspiel(Bauspiel.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isRefused {
                Button(L10n.tr("Open System Settings"), action: Permissions.openLocalNetworkSettings)
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// It is looked at once a minute, so seconds are "now".
    static func moment(_ date: Date) -> String {
        (date.timeIntervalSinceNow > -60 ? Date.now : date).formatted(
            Date.RelativeFormatStyle(presentation: .named, locale: Locale(identifier: L10n.shared.language.rawValue))
        )
    }

    /// `482913` as `482 913`, left to right in every language.
    static func spaced(_ digits: String) -> String { "\u{2066}\(digits.prefix(3)) \(digits.dropFirst(3))\u{2069}" }

    /// A name reads in its own direction.
    static func isolated(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }
}
