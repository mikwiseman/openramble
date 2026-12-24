import Foundation

/// Windows whose names are never read, whatever the switch says.
///
/// Unsure means no: a browser that isn't known here is not read at all, since
/// its private windows could look like any other.
public enum WindowPrivacy {
    public enum Browser: Sendable, Equatable {
        /// Adds it to the title of the page: "Page, Private Browsing", in the
        /// language of the Mac.
        case safari
        /// Says it in the title, after its own name: "Page - Google Chrome
        /// (Incognito)", in the language of the Mac.
        case chromium(name: String)
    }

    /// Browsers whose private windows can be told apart.
    public static func browser(_ bundle: String?) -> Browser? {
        switch bundle?.lowercased() {
        case "com.apple.safari": .safari
        case "com.google.chrome": .chromium(name: "Google Chrome")
        case "com.microsoft.edgemac": .chromium(name: "Microsoft Edge")
        default: nil
        }
    }

    /// Password managers and the windows of the system that ask for a password.
    public static func isNeverRead(_ bundle: String?) -> Bool {
        guard let bundle = bundle?.lowercased() else { return true }
        return never.contains { bundle == $0 || bundle.hasPrefix($0 + ".") }
    }

    private static let never: Set<String> = [
        "is.waiwai.dictation", "com.apple.passwords", "com.apple.keychainaccess", "com.apple.securityagent",
        "com.apple.loginwindow", "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop", "com.lastpass.lastpass", "com.lastpass.lastpassmacdesktop",
        "com.dashlane.dashlanephonefinal", "com.dashlane.dashlane", "org.keepassxc.keepassxc",
        "com.markmcguill.strongbox", "com.hicknhacksoftware.macpass", "me.proton.pass", "com.nordpass.macos.app",
        "com.nordsec.nordpass", "com.callpod.keepermac", "in.sinew.enpass-desktop", "com.siber.roboform",
        "com.outercorner.secrets",
    ]

    /// `page` is the title of the web page itself. Only Safari is asked for it.
    public static func isPrivate(window title: String, page: String? = nil, in bundle: String?) -> Bool {
        switch browser(bundle) {
        case nil: return false
        case .safari:
            // Every other window is called like its page. The "IsSecure" in the
            // window's identifier is no help: it says false on both.
            guard let page, !page.isEmpty else { return true }
            return page != title
        case .chromium(let name):
            guard let end = title.range(of: name, options: .backwards) else { return true }
            return title[end.upperBound...].contains { "([（".contains($0) } || title.contains("InPrivate")
        }
    }

    /// What Chrome, Edge and apps built with Electron want to hear before they
    /// show the Accessibility interface their page, and not only its title.
    public static func wishForThePage(in bundle: String?, isElectron: Bool) -> String? {
        guard !isNeverRead(bundle) else { return nil }
        if case .chromium = browser(bundle) { return "AXEnhancedUserInterface" }
        return isElectron ? "AXManualAccessibility" : nil
    }
}
