import AppKit
import DictationCore
import SwiftUI

/// The dictation key in the sentence. Holding it with the mouse is holding the
/// real key, and it goes down when the real one does. A click, Space or
/// VoiceOver opens the keys to choose from.
struct KeyWord: View {
    var state: AppState
    let name: String
    let role: WindowType.Role
    @StateObject private var echo = KeyEcho()
    @State private var isPressed = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        KeyFace(name: name, size: role.size, isDown: isDown, isHovered: isHovered)
            .accessibilityHidden(true)
            .overlay { menu }
            .overlay {
                KeyMouse(state: state, isPressed: $isPressed)
                    .accessibilityHidden(true)
            }
            .onHover { isHovered = $0 }
            .onAppear(perform: listen)
            .onDisappear { echo.stop() }
            // ⌘Tab leaves with the key down, and the app that it goes to hears
            // the key come up.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                echo.stop()
                listen()
            }
    }

    private func listen() {
        let state = state
        echo.start(for: { state.hotkey })
    }

    /// Held in another app, the key is not heard here, but the dictation is.
    private var isDown: Bool {
        if isPressed || echo.isDown { return true }
        let isOpen = state.dictationState == .preparing || state.dictationState == .listening
        return isOpen && !state.isHandsFreeActive
    }

    /// For the keyboard and VoiceOver. The mouse belongs to `KeyMouse`.
    private var menu: some View {
        Menu {
            Picker(L10n.tr("Dictation key"), selection: state.binding(\.hotkey)) {
                ForEach(DictationHotkey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: KeyFace.radius(role.size), style: .continuous), isShown: isFocused))
        .disabled(state.dictationState != .idle)
        .accessibilityLabel(L10n.tr("Dictation key"))
        .accessibilityValue(state.hotkey.title)
        .accessibilityHint(L10n.tr("The key you hold down while dictating"))
    }
}

/// How the key looks: a little smaller than the words round it, flat, with one fine edge. It sinks
/// a little while the real key is down.
struct KeyFace: View {
    let name: String
    /// Of the sentence it stands in.
    let size: CGFloat
    let isDown: Bool
    let isHovered: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorSchemeContrast) private var contrast

    /// A key of its letters: high enough for the tail of a g.
    private static let height: CGFloat = 1.32
    private static func letters(_ size: CGFloat) -> CGFloat { size * 0.92 }
    /// The letters stand on the line of the sentence and are a little smaller, so in the middle of
    /// their key they would pull it down. By this much it stands higher round them.
    private static let lift: CGFloat = 0.03
    /// Between the key and the comma that follows it, which brings some air of its own.
    static func air(_ size: CGFloat) -> CGFloat { size * 0.02 }
    static func radius(_ size: CGFloat) -> CGFloat { letters(size) * 0.3 }

    var body: some View {
        let letters = Self.letters(size)
        let shape = RoundedRectangle(cornerRadius: Self.radius(size), style: .continuous)
        let travels = isDown && !still
        // A key that may not move changes its colour instead.
        let swaps = isDown && still
        let role = WindowType.Role(face: .text, size: letters, lineHeight: letters * 1.24, tracking: -0.02, tabular: false)

        Text(verbatim: name)
            .written(role, swaps ? Bauspiel.Palette.onKeyEdge : Bauspiel.Palette.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, letters * 0.4)
            .padding(.top, letters * Self.lift * 2)
            .frame(minWidth: letters * Self.height)
            .frame(height: letters * Self.height)
            .background(isHovered && !swaps ? Bauspiel.Palette.well : .clear, in: shape)
            .background(swaps ? Bauspiel.Palette.keyEdge : Bauspiel.Palette.keyFace, in: shape)
            .overlay { shape.strokeBorder(KeyCap.edge(contrast), lineWidth: 1) }
            .offset(y: travels ? Bauspiel.Motion.flatTravel : 0)
            .animation(isDown ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isDown)
            .animation(Bauspiel.Motion.quick, value: isHovered)
    }
}

// MARK: - The mouse

/// The mouse on the key. A menu opens as soon as the mouse goes down, so what a
/// press is, a hold or a click, is decided here before a menu can.
private struct KeyMouse: NSViewRepresentable {
    var state: AppState
    @Binding var isPressed: Bool

    func makeNSView(context: Context) -> KeyMouseView { KeyMouseView() }

    func updateNSView(_ view: KeyMouseView, context: Context) {
        view.state = state
        view.toolTip = state.hotkeyWarning ?? L10n.tr("The key you hold down while dictating")
        view.pressed = { isPressed = $0 }
    }

    static func dismantleNSView(_ view: KeyMouseView, coordinator: ()) { view.letGo() }
}

private final class KeyMouseView: NSView {
    var state: AppState?
    var pressed: (Bool) -> Void = { _ in }
    private var press = CapPress() {
        didSet { if press.isDown != oldValue.isDown { pressed(press.isDown) } }
    }
    private var wait: Task<Void, Never>?

    /// The window goes along with the mouse where nothing else wants it.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let state else { return }
        act(press.down(isTaking: state.dictationState != .idle, isHandsFree: state.isHandsFreeActive))
        wait?.cancel()
        wait = Task { [weak self] in
            try? await Task.sleep(for: CapPress.hold)
            guard !Task.isCancelled, let self else { return }
            self.act(self.press.heldLongEnough())
        }
    }

    override func mouseUp(with event: NSEvent) {
        wait?.cancel()
        act(press.up())
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { letGo() }
    }

    func letGo() {
        wait?.cancel()
        act(press.gone())
    }

    private func act(_ act: CapPress.Act?) {
        switch act {
        case .start: state?.handleHardwareTriggerCommand(.start(handsFree: false))
        case .stop: state?.handleHardwareTriggerCommand(.stop)
        case .choose: choose()
        case nil: break
        }
    }

    private func choose() {
        guard let state, state.dictationState == .idle else { return }
        let menu = NSMenu()
        for key in DictationHotkey.allCases {
            let item = NSMenuItem(title: key.title, action: #selector(chosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = key == state.hotkey ? .on : .off
            menu.addItem(item)
        }
        menu.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: self)
    }

    @objc private func chosen(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String, let key = DictationHotkey(rawValue: name) else { return }
        state?.hotkey = key
    }
}
