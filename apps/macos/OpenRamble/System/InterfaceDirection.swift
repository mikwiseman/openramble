import AppKit
import DictationCore
import SwiftUI

/// Which way the interface runs, and who decides.
///
/// macOS decides once, when AppKit starts, which way window frames run: the
/// title bar buttons, toolbars, the side a sidebar sits on. Choosing a
/// right-to-left language for one app is not enough to turn them. Measured on
/// macOS 27: an app launched in Hebrew on an English Mac keeps left-to-right
/// frames, Apple's own Calculator included. SwiftUI content can be turned at
/// any moment, and a right-to-left split view inside a left-to-right frame
/// leaves an empty band where macOS still expects the sidebar.
///
/// So the app says its direction itself, at launch, and until the next launch
/// a frame keeps the direction it started with while the content inside it
/// follows the language at once.
enum InterfaceDirection {
    /// The two launch arguments macOS reads for a right-to-left interface.
    static let launchKeys = ["AppleTextDirection", "NSForceRightToLeftWritingDirection"]

    /// The launch arguments with this language's direction added. A direction
    /// given on the command line wins, so a developer can still force one.
    static func launchArguments(adding language: AppLanguage, to arguments: [String: Any]) -> [String: Any] {
        guard language.isRightToLeft else { return arguments }
        var result = arguments
        for key in launchKeys where result[key] == nil { result[key] = true }
        return result
    }

    /// Call before AppKit starts: it reads the direction once. Only the
    /// launch arguments of this run change; nothing is stored.
    static func applyAtLaunch(language: AppLanguage, defaults: UserDefaults = .standard) {
        guard language.isRightToLeft else { return }
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(
            launchArguments(adding: language, to: arguments),
            forName: UserDefaults.argumentDomain
        )
    }

    /// The direction of window frames in this run.
    static func ofFrames(appKit: NSUserInterfaceLayoutDirection) -> LayoutDirection {
        appKit == .rightToLeft ? .rightToLeft : .leftToRight
    }

    /// The direction of what is written and drawn inside a window.
    static func ofContent(in language: AppLanguage) -> LayoutDirection {
        language.isRightToLeft ? .rightToLeft : .leftToRight
    }
}

extension View {
    /// For a view whose shape macOS shares with the window frame, such as a
    /// split view with a sidebar: it runs the way the frame does. Give its
    /// columns `followingInterfaceLanguage()` so their content still follows
    /// the language.
    @MainActor
    func followingTheWindowFrame() -> some View {
        environment(\.layoutDirection, InterfaceDirection.ofFrames(appKit: NSApplication.shared.userInterfaceLayoutDirection))
    }
}
