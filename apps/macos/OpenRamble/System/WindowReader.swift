import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import Foundation

/// The names in the window a person dictates into, for that one dictation.
///
/// The edge of the system: what a window shows is read here and nowhere else,
/// only while `AppState.useWindowNames` is on. The words of the window stay in
/// this call. What comes out is a short list of names, and `AppState` forgets
/// it when the dictation ends.
public protocol WindowNamesReading: Sendable {
    /// `own` is what Ramble wrote lately: a name it misspelt there is no name.
    func names(in target: TargetApplication?, writtenByRamble own: [String]) async -> [String]
}

public struct SystemWindowNamesReader: WindowNamesReading {
    /// Off the main thread: a busy application answers late, and the key and
    /// the microphone must never wait for it.
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.window-names", qos: .userInitiated)

    public init() {}

    public func names(in target: TargetApplication?, writtenByRamble own: [String]) async -> [String] {
        guard let target, target.processIdentifier != getpid() else { return [] }
        let (pid, bundle) = (target.processIdentifier, target.bundleIdentifier)
        return await withCheckedContinuation { answer in
            Self.queue.async {
                let window = WindowReader(pid: pid, bundleIdentifier: bundle).read()
                answer.resume(returning: WindowNames.extract(from: window.pieces, writtenByRamble: own))
            }
        }
    }
}

/// Reads what one window shows through the Accessibility interface: only what
/// is on the screen, for a short time, and nothing from a password field, a
/// private window or a password manager.
struct WindowReader {
    /// Reading ends here, with the names found so far. The other application
    /// answers on its own main thread, so this is also its share.
    static let timeLimit: Duration = .milliseconds(300)
    static let mostElements = 1_500

    let pid: pid_t
    let bundleIdentifier: String?

    enum End: String { case done, noWindow, isPrivate, timeWasUp, tooMany }

    struct Reading {
        var pieces: [WindowPiece] = []
        var elements = 0
        var end = End.done
    }

    func read() -> Reading {
        var reading = Reading()
        let app = Self.patient(AXUIElementCreateApplication(pid))
        guard !IsSecureEventInputEnabled(), !WindowPrivacy.isNeverRead(bundleIdentifier),
              WindowPrivacy.browser(bundleIdentifier) != nil || !Self.isBrowser(bundleIdentifier)
        else { reading.end = .isPrivate; return reading }
        guard let window = Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute)
        else { reading.end = .noWindow; return reading }

        let title = Self.text(window, kAXTitleAttribute) ?? ""
        guard !WindowPrivacy.isPrivate(
            window: title, identifier: Self.text(window, kAXIdentifierAttribute),
            toolbar: WindowPrivacy.browser(bundleIdentifier) == .safari ? Self.toolbarTexts(window) : nil, in: bundleIdentifier
        ) else { reading.end = .isPrivate; return reading }

        let clock = ContinuousClock()
        let end = clock.now + Self.timeLimit
        if let field = Self.element(app, kAXFocusedUIElementAttribute), !Self.isSecret(field),
           let text = Self.writing(in: field) { reading.pieces.append(WindowPiece(.field, text)) }

        let frame = Self.frame(of: window)
        var waiting: [(element: AXUIElement, isRow: Bool)] = [(window, false)]
        while let next = waiting.popLast() {
            guard reading.elements < Self.mostElements else { reading.end = .tooMany; break }
            guard clock.now < end else { reading.end = .timeWasUp; break }
            reading.elements += 1
            guard let seen = Look(next.element), !seen.isSkipped else { continue }
            if let frame, let place = seen.frame, !place.isEmpty, !place.intersects(frame) { continue }
            let isRow = next.isRow || seen.isList
            if seen.isWriting {
                if let text = Self.writing(in: next.element) { reading.pieces.append(WindowPiece(isRow ? .row : .text, text)) }
                continue
            }
            if let text = seen.words { reading.pieces.append(WindowPiece(isRow ? .row : .text, text)) }
            // The last one is looked at first, so the order of the window stays.
            for child in seen.children.reversed() { waiting.append((child, isRow)) }
        }
        if !title.isEmpty { reading.pieces.append(WindowPiece(.title, title)) }
        return reading
    }

    // MARK: - One element

    /// What one element says about itself, asked in one question: every
    /// question is a round trip to the other application.
    private struct Look {
        let role: String
        let isSecret: Bool
        let words: String?
        let frame: CGRect?
        let children: [AXUIElement]

        private static let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            "AXFrame", kAXVisibleRowsAttribute, kAXChildrenAttribute,
        ]

        init?(_ element: AXUIElement) {
            var answer: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, [], &answer) == .success,
                  let values = answer as? [CFTypeRef], values.count == Self.attributes.count else { return nil }
            role = values[0] as? String ?? ""
            isSecret = values[1] as? String == kAXSecureTextFieldSubrole
            let isText = role == kAXStaticTextRole || role == "AXHeading" || role == kAXTextFieldRole
            words = isText && !isSecret
                ? [values[2], values[3], values[4]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
                : [values[3], values[4]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
            var place = CGRect.zero
            if CFGetTypeID(values[5]) == AXValueGetTypeID(), AXValueGetValue(values[5] as! AXValue, .cgRect, &place) {
                frame = place
            } else {
                frame = nil
            }
            let rows = WindowReader.elements(values[6])
            children = rows.isEmpty ? WindowReader.elements(values[7]) : rows
        }

        var isWriting: Bool { role == kAXTextAreaRole }
        var isList: Bool { [kAXTableRole, kAXOutlineRole, kAXListRole, kAXBrowserRole].contains(role) }
        /// The application's own words, and what no one may read.
        var isSkipped: Bool {
            isSecret || [
                kAXMenuBarRole, kAXMenuRole, kAXMenuButtonRole, kAXToolbarRole, kAXPopUpButtonRole, kAXScrollBarRole,
                kAXRulerRole, kAXSliderRole,
            ].contains(role)
        }
    }

    /// The part of a text that is on the screen. A long document is never asked
    /// for as a whole.
    private static func writing(in element: AXUIElement) -> String? {
        if let range = value(element, kAXVisibleCharacterRangeAttribute) {
            var part: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, range, &part
            ) == .success, let text = part as? String, !text.isEmpty { return text }
        }
        if let count = value(element, kAXNumberOfCharactersAttribute) as? Int, count > WindowNames.mostCharacters { return nil }
        return text(element, kAXValueAttribute)
    }

    /// The plain text in the window's toolbar, not in its fields or buttons.
    private static func toolbarTexts(_ window: AXUIElement) -> [String]? {
        guard let children = value(window, kAXChildrenAttribute).map(elements),
              let toolbar = children.first(where: { text($0, kAXRoleAttribute) == kAXToolbarRole }) else { return nil }
        var texts: [String] = [], waiting = [toolbar], left = 60
        while let next = waiting.popLast(), left > 0 {
            left -= 1
            switch text(next, kAXRoleAttribute) {
            case kAXStaticTextRole: texts.append(text(next, kAXValueAttribute) ?? "")
            case kAXToolbarRole, kAXGroupRole: waiting += value(next, kAXChildrenAttribute).map(elements) ?? []
            default: break
            }
        }
        return left > 0 ? texts : nil
    }

    private static func isSecret(_ element: AXUIElement) -> Bool {
        text(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func text(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func element(_ from: AXUIElement, _ attribute: String) -> AXUIElement? {
        // Another application names the type, so it is checked, as in
        // `SystemFocusedFieldReader`.
        guard let found = Self.value(from, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return patient(found as! AXUIElement)
    }

    /// One answer may not eat the whole time. The limit belongs to the
    /// reference, so every one gets it.
    private static func patient(_ element: AXUIElement) -> AXUIElement {
        AXUIElementSetMessagingTimeout(element, 0.1)
        return element
    }

    private static func elements(_ value: CFTypeRef) -> [AXUIElement] {
        guard CFGetTypeID(value) == CFArrayGetTypeID(), let all = value as? [CFTypeRef] else { return [] }
        return all.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { patient($0 as! AXUIElement) }
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var place = CGRect.zero
        guard let found = Self.value(window, "AXFrame"), CFGetTypeID(found) == AXValueGetTypeID(),
              AXValueGetValue(found as! AXValue, .cgRect, &place), !place.isEmpty else { return nil }
        return place
    }

    /// An application that opens web pages. One that `WindowPrivacy` doesn't
    /// know could have a private window that looks like any other.
    private static func isBrowser(_ bundle: String?) -> Bool {
        guard let bundle, let page = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: page).contains {
            Bundle(url: $0)?.bundleIdentifier?.caseInsensitiveCompare(bundle) == .orderedSame
        }
    }
}
