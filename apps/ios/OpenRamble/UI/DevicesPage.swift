import DictationCore
import RambleDevices
import SwiftUI

/// The person's own devices, which keep one dictionary and one set of numbers.
/// Adding one takes three steps: choose it, compare six digits, done.
struct DevicesPage: View {
    @Environment(Devices.self) private var devices

    var body: some View {
        DevicesContent(view: devices.view, isRefused: devices.isRefused, tell: devices.tell)
            // This device says its name to others only while the page is open.
            .onDisappear { devices.tell(.adding(false)) }
    }
}

struct DevicesContent: View {
    let view: DevicesView
    let isRefused: Bool
    let tell: (DeviceEvent) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your devices")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    if view.asking == nil { note }
                }
                if let asking = view.asking {
                    question(asking)
                } else {
                    let shown = view.adding ? view.nearby : view.devices
                    if !shown.isEmpty {
                        list(shown)
                    } else if view.adding, problem == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                if let problem { trouble(problem) }
                if view.asking == nil {
                    if view.adding {
                        Button("Cancel") { tell(.adding(false)) }.buttonStyle(SoftButtonStyle(wide: true))
                    } else {
                        // Once there is a device, the page is about it.
                        if view.devices.isEmpty {
                            Button("Add a device") { tell(.adding(true)) }.buttonStyle(.inkWide)
                        } else {
                            Button("Add a device") { tell(.adding(true)) }.buttonStyle(SoftButtonStyle(wide: true))
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background { NeutralSurface() }
        .navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: view)
        .announces(view.asking.map { String(localized: Self.words($0)) } ?? problem.map { String(localized: $0) })
    }

    private var note: some View {
        Text(view.adding
            ? "Open Ramble on the other device and choose “\(String(localized: "Add a device"))” in its settings too. Both have to be on the same network."
            : "The dictionary and your numbers stay the same on all of them, over your own network, without the internet.")
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func list(_ devices: [DevicesView.Device]) -> some View {
        VStack(spacing: 0) {
            ForEach(devices) { device in
                if device.id != devices.first?.id {
                    Bauspiel.Palette.hairline.frame(height: 1).padding(.leading, 40)
                }
                row(device)
            }
        }
    }

    private func row(_ device: DevicesView.Device) -> some View {
        // The button goes under the name at the largest text.
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return row {
            HStack(spacing: 12) {
                Image(["iphone", "ipad", "android"].contains(device.kind) ? "il-phone" : "il-device")
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: device.name)
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    if let date = device.lastSynced {
                        // Every minute, so that "a minute ago" stays true.
                        TimelineView(.everyMinute) { _ in
                            Text("Last synced: \(Self.moment(date))")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if view.adding {
                Button("Connect") { tell(.add(id: device.id)) }
                    .buttonStyle(.ink)
                    .accessibilityLabel(Text(verbatim: "\(String(localized: "Connect")): \(device.name)"))
            } else {
                Button("Forget") { tell(.forget(id: device.id)) }
                    .buttonStyle(.soft)
                    .accessibilityLabel(Text(verbatim: "\(String(localized: "Forget")): \(device.name)"))
            }
        }
        .padding(.vertical, 12)
    }

    private static func words(_ asking: DevicesView.Asking) -> LocalizedStringResource {
        asking.waits
            ? "Now answer on \(isolated(asking.name))."
            : "Does \(isolated(asking.name)) show the same number?"
    }

    /// Six digits, the same on both screens, and the one question about them.
    private func question(_ asking: DevicesView.Asking) -> some View {
        VStack(spacing: 24) {
            Text(Self.words(asking))
                .typeset(Bauspiel.Typography.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: Self.spaced(asking.digits))
                .font(.system(size: 56, weight: .regular).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                // One digit after another, not "four hundred and eighty-two thousand".
                .accessibilityLabel(asking.digits.map(String.init).joined(separator: " "))
            if !asking.waits {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { answers }
                    VStack(spacing: 12) { answers }
                }
            }
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    @ViewBuilder private var answers: some View {
        Button("No") { tell(.compared(same: false)) }.buttonStyle(SoftButtonStyle(wide: true))
        Button("Yes, the same") { tell(.compared(same: true)) }.buttonStyle(.inkWide)
    }

    private var problem: LocalizedStringResource? {
        if isRefused, view.adding || !view.devices.isEmpty {
            return "Allow Ramble to use your local network in Settings."
        }
        return switch view.problem {
        case .noNetwork: "Ramble can’t see your network. Connect both devices to the same Wi-Fi and try again."
        case .differed: "The numbers were not the same, so nothing was shared. Try again."
        case .needsUpdate: "Update Ramble on both devices, then try again."
        case .lost: "The connection was lost. Try again."
        case nil: nil
        }
    }

    private func trouble(_ words: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SignView(sign: .needsYou, size: 16)
                Text(words)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if isRefused {
                Button("Open Settings") { SettingsView.openSettings() }.buttonStyle(.soft)
            }
        }
    }

    /// It is looked at once a minute, so seconds are "now".
    static func moment(_ date: Date) -> String {
        (date.timeIntervalSinceNow > -60 ? Date.now : date).formatted(.relative(presentation: .named))
    }

    /// `482913` as `482 913`, left to right in every language.
    static func spaced(_ digits: String) -> String { "\u{2066}\(digits.prefix(3)) \(digits.dropFirst(3))\u{2069}" }

    /// A name reads in its own direction.
    static func isolated(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }
}
