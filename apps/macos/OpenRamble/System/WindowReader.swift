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
    /// Every list replaces the one before: some applications show their page
    /// only seconds after they are asked. `own` is what Ramble wrote lately: a
    /// name it misspelt there is no name.
    func names(in target: TargetApplication?, writtenByRamble own: [String]) -> AsyncStream<[String]>
}

public struct SystemWindowNamesReader: WindowNamesReading {
    /// Off the main thread: a busy application answers late, and the key and
    /// the microphone must never wait for it.
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.window-names", qos: .userInitiated)
    /// Chrome shows its page 2.5 seconds after it is asked.
    private static let looks = 20, pause = Duration.milliseconds(250)

    public init() {}

    public func names(in target: TargetApplication?, writtenByRamble own: [String]) -> AsyncStream<[String]> {
        AsyncStream { answer in
            guard let target, target.processIdentifier != getpid() else { return answer.finish() }
            let reader = WindowReader(pid: target.processIdentifier, bundleIdentifier: target.bundleIdentifier)
            let work = Task {
                defer { answer.finish() }
                let first = await Self.look(reader, own)
                answer.yield(first.names)
                guard first.end == .done, !first.sawPage, !Task.isCancelled,
                      let wish = await Self.onQueue({ reader.askForThePage() }) else { return }
                // The wish is taken back as soon as the page was read or the
                // take has ended: a page that is shown costs its app work.
                defer { Self.queue.async { reader.takeBack(wish) } }
                for _ in 0..<Self.looks {
                    guard (try? await Task.sleep(for: Self.pause)) != nil else { return }
                    let next = await Self.look(reader, own)
                    guard next.sawPage || next.end == .isPrivate else { continue }
                    if next.sawPage { answer.yield(next.names) }
                    return
                }
            }
            answer.onTermination = { _ in work.cancel() }
        }
    }

    private struct Seen: Sendable {
        let names: [String]
        let end: WindowReader.End
        let sawPage: Bool
    }

    private static func look(_ reader: WindowReader, _ own: [String]) async -> Seen {
        await onQueue {
            let window = reader.read()
            return Seen(
                names: WindowNames.extract(from: window.pieces, writtenByRamble: own), end: window.end, sawPage: window.sawPage
            )
        }
    }

    private static func onQueue<Answer: Sendable>(_ work: @escaping @Sendable () -> Answer) async -> Answer {
        await withCheckedContinuation { answer in queue.async { answer.resume(returning: work()) } }
    }
}

/// Reads what one window shows through the Accessibility interface: only what
/// is on the screen, for a short time, and nothing from a password field, a
/// private window or a password manager.
struct WindowReader: Sendable {
    /// Reading ends here, with the names found so far. The other application
    /// answers on its own main thread, so this is also its share.
    /// One late answer can add a tenth of a second, so it is over after 0.3.
    static let timeLimit: Duration = .milliseconds(200)
    static let mostElements = 1_500

    let pid: pid_t
    let bundleIdentifier: String?

    enum End: String, Sendable { case done, noWindow, isPrivate, timeWasUp, tooMany }

    struct Reading {
        var pieces: [WindowPiece] = []
        var elements = 0
        /// Whether a web page was among them, and not only the frame around it.
        var sawPage = false
        var end = End.done
    }

    func read() -> Reading {
        var reading = Reading()
        let clock = ContinuousClock()
        let end = clock.now + Self.timeLimit
        let app = Self.patient(AXUIElementCreateApplication(pid))
        guard !IsSecureEventInputEnabled(), !WindowPrivacy.isNeverRead(bundleIdentifier),
              WindowPrivacy.browser(bundleIdentifier) != nil || !Self.isBrowser(bundleIdentifier)
        else { reading.end = .isPrivate; return reading }
        guard let window = Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute)
        else { reading.end = .noWindow; return reading }

        let title = Self.text(window, kAXTitleAttribute) ?? ""
        let page = WindowPrivacy.browser(bundleIdentifier) == .safari ? Self.pageTitle(in: window, until: end) : nil
        guard !WindowPrivacy.isPrivate(window: title, page: page, in: bundleIdentifier)
        else { reading.end = .isPrivate; return reading }

        if let field = Self.element(app, kAXFocusedUIElementAttribute), !Self.isSecret(field),
           let text = Self.writing(in: field) { reading.pieces.append(WindowPiece(.field, text)) }

        let frame = Self.frame(of: window)
        var waiting: [(element: AXUIElement, isRow: Bool)] = [(window, false)]
        while let next = waiting.popLast() {
            guard reading.elements < Self.mostElements else { reading.end = .tooMany; break }
            guard clock.now < end else { reading.end = .timeWasUp; break }
            reading.elements += 1
            guard let seen = Look(next.element), !seen.isSkipped else { continue }
            if let frame, let place = seen.frame, !place.isEmpty {
                // Chrome puts what lies below the edge on the edge, one point
                // thin. Nothing that thin can be read by a person either.
                let visible = place.intersection(frame)
                guard visible.width > 3, visible.height > 3 else { continue }
            }
            if seen.role == "AXWebArea" { reading.sawPage = true }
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

    /// Asks an application that keeps its page to itself to show it. Nothing
    /// where someone else, VoiceOver for one, has asked already: it would lose
    /// the page when the wish is taken back.
    func askForThePage() -> String? {
        let isElectron = NSRunningApplication(processIdentifier: pid)?.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appending(path: "Contents/Frameworks/Electron Framework.framework").path)
        } ?? false
        guard !NSWorkspace.shared.isVoiceOverEnabled,
              let wish = WindowPrivacy.wishForThePage(in: bundleIdentifier, isElectron: isElectron) else { return nil }
        let app = Self.patient(AXUIElementCreateApplication(pid))
        guard Self.value(app, wish) as? Bool != true else { return nil }
        // Chrome answers "not implemented" and does it all the same.
        AXUIElementSetAttributeValue(app, wish as CFString, kCFBooleanTrue)
        return wish
    }

    func takeBack(_ wish: String) {
        AXUIElementSetAttributeValue(Self.patient(AXUIElementCreateApplication(pid)), wish as CFString, kCFBooleanFalse)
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

    /// What the web page in a window calls itself, asked before anything on the
    /// page is read. Lists, a sidebar and the toolbar are not looked into.
    private static func pageTitle(in window: AXUIElement, until end: ContinuousClock.Instant) -> String? {
        var waiting = [window], looked = 0
        while looked < waiting.count, looked < 60, ContinuousClock.now < end {
            let next = waiting[looked]
            looked += 1
            switch text(next, kAXRoleAttribute) {
            case "AXWebArea":
                return [kAXTitleAttribute, kAXDescriptionAttribute].lazy.compactMap { text(next, $0) }.first { !$0.isEmpty }
            case kAXWindowRole, kAXSplitGroupRole, kAXTabGroupRole, kAXGroupRole, kAXScrollAreaRole:
                waiting += value(next, kAXChildrenAttribute).map(elements) ?? []
            default: break
            }
        }
        return nil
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
