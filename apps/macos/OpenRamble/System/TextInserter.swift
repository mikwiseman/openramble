import AppKit
import Carbon.HIToolbox
import DictationCore
import Foundation

// MARK: - Clipboard

/// Write the dictated text to the clipboard.
public protocol DictationPasteboard: Sendable {
    /// Keep valid previous contents in memory and put local text.
    func beginHostOnlyWrite(_ text: String) throws -> PasteboardTransaction
    /// When an application first read the dictated text; `nil` while nobody has.
    ///
    /// The receipt that a paste landed: no read means nothing was pasted. A
    /// read does not say who made it, so an app that polls the clipboard
    /// during the wait (Claude does, every 500 ms in bursts) spends it as well.
    /// Once the transaction is restored no read can be added, so asking after
    /// `restore` gives the final answer.
    func firstRead(of transaction: PasteboardTransaction) -> ContinuousClock.Instant?
    /// Whether the board still holds what this transaction put there. `false`
    /// once anyone has copied something else.
    func stillHolds(_ transaction: PasteboardTransaction) -> Bool
    /// Return the original content only if the post still belongs to us.
    func restore(_ transaction: PasteboardTransaction) throws
}

public struct PasteboardTransaction: Sendable, Equatable {
    fileprivate let id: UUID

    init(id: UUID = UUID()) {
        self.id = id
    }
}

private final class PasteboardTransactionStorage: @unchecked Sendable {
    struct Snapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
        let ownedChangeCount: Int
    }

    /// What is left of the transaction at the time of restore.
    enum Claim {
        /// Snapshot is still in memory - restoration is possible.
        case snapshot(Snapshot)
        /// Privacy budget has already erased the contents; All that remains is the ownership counter.
        /// According to it, restore distinguishes “a person has already copied his own” from “previous
        /// contents are lost forever."
        case expired(ownedChangeCount: Int)
        /// There was no transaction or it has already been restored.
        case missing
    }

    private let lock = NSLock()
    private var snapshots: [UUID: Snapshot] = [:]
    /// Tombstone expired snapshot. There is no content here - only Int,
    /// therefore the privacy budget is not violated.
    private var expiredOwnership: [UUID: Int] = [:]
    /// When the dictation was first handed to a reader. Instants only.
    private var firstReads: [UUID: ContinuousClock.Instant] = [:]
    private let lifetime: TimeInterval

    init(lifetime: TimeInterval) {
        self.lifetime = lifetime
    }

    func insert(_ snapshot: Snapshot, for id: UUID) {
        lock.lock()
        // The insertion lane admits one transaction at a time, so every earlier
        // one is finished: its tombstone and receipt mean nothing any more, and
        // the dictionaries do not grow indefinitely.
        expiredOwnership.removeAll()
        firstReads.removeAll()
        snapshots[id] = snapshot
        lock.unlock()

        // Even if the calling task died between write and restore, the
        // sensitive snapshot does not survive the privacy budget. Five seconds:
        // the three-second wait for the target to read ⌘V, up to half a second
        // to release modifiers, and a reserve for the scheduler.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + lifetime) { [weak self] in
            self?.expire(id)
        }
    }

    /// Hand the dictation over, but only while the transaction is open, and
    /// note the moment.
    ///
    /// Under the lock, so it never interleaves with `take`: a read that wins is
    /// on record before the restore decides anything, and one that loses is
    /// never handed the dictation after the person's clipboard is back. AppKit
    /// may give that late reader whatever the board holds by then, so the wait
    /// lets our main thread serve a pending read before the restore.
    func provide(for id: UUID, _ handOver: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard snapshots[id] != nil || expiredOwnership[id] != nil else { return }
        handOver()
        if firstReads[id] == nil { firstReads[id] = .now }
    }

    func firstRead(_ id: UUID) -> ContinuousClock.Instant? {
        lock.withLock { firstReads[id] }
    }

    /// The board's change count while it was ours; `nil` once restored.
    func ownedChangeCount(_ id: UUID) -> Int? {
        lock.withLock { snapshots[id]?.ownedChangeCount ?? expiredOwnership[id] }
    }

    func take(_ id: UUID) -> Claim {
        lock.lock()
        defer { lock.unlock() }
        if let snapshot = snapshots.removeValue(forKey: id) {
            return .snapshot(snapshot)
        }
        if let owned = expiredOwnership.removeValue(forKey: id) {
            return .expired(ownedChangeCount: owned)
        }
        return .missing
    }

    private func expire(_ id: UUID) {
        lock.lock()
        if let snapshot = snapshots.removeValue(forKey: id) {
            expiredOwnership[id] = snapshot.ownedChangeCount
        }
        lock.unlock()
    }
}

/// Serves the dictated text to whichever application reads it first.
///
/// AppKit asks for the data at most once per write and caches the answer, and
/// it asks on the main thread. That single call is the read receipt. It comes
/// in the common run-loop modes, so a save panel, alert or menu of ours does
/// not hold it up; only a main thread that is busy does.
private final class DictationDataProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let text: String
    private let id: UUID
    private let transactions: PasteboardTransactionStorage

    init(text: String, id: UUID, transactions: PasteboardTransactionStorage) {
        self.text = text
        self.id = id
        self.transactions = transactions
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?,
        item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        transactions.provide(for: id) {
            item.setString(text, forType: type)
        }
    }
}

/// A clipboard limited to this computer.
///
/// A regular recording sends the content to the Universal Clipboard, and the dictated
/// the text appears on all Apple ID devices via iCloud - directly contrary to
/// product promise. `prepareForNewContents(with: .currentHostOnly)` is
/// disables, and marks ask buffer managers not to save the entry to history.
///
/// Naked `clearContents()` is prohibited here, and this is checked separately -
/// `scripts/check-network-surface.sh`.
public struct HostOnlyPasteboard: DictationPasteboard {
    /// The convention of third-party clipboard managers is “do not save.”
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    /// Board name. In the appendix - general; in the test its own, so that the run does not overwrite
    /// what the person copied at that moment.
    private let name: String
    private let writeObjects: @Sendable (NSPasteboard, [NSPasteboardWriting]) -> Bool
    private let transactions: PasteboardTransactionStorage

    public init(name: String = NSPasteboard.Name.general.rawValue) {
        self.init(name: name, snapshotLifetime: 5) { pasteboard, objects in
            pasteboard.writeObjects(objects)
        }
    }

    init(
        name: String,
        snapshotLifetime: TimeInterval = 5,
        writeObjects: @escaping @Sendable (NSPasteboard, [NSPasteboardWriting]) -> Bool = {
            pasteboard, objects in
            pasteboard.writeObjects(objects)
        }
    ) {
        self.name = name
        self.writeObjects = writeObjects
        self.transactions = PasteboardTransactionStorage(lifetime: snapshotLifetime)
    }

    public func beginHostOnlyWrite(_ text: String) throws -> PasteboardTransaction {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        let observedChangeCount = pasteboard.changeCount
        let snapshot = materializeSnapshot(from: pasteboard)
        // Materializing a lazy clipboard promise can block in another
        // process. If the user copied something while that read was
        // suspended, do not overwrite the newer clipboard when it
        // eventually returns.
        guard pasteboard.changeCount == observedChangeCount else {
            throw TextInsertionError.clipboardWriteFailed
        }

        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let ownedChangeCount = pasteboard.changeCount
        let transaction = PasteboardTransaction()
        // On record before the item is visible, so a reader that comes at once
        // is served rather than refused.
        transactions.insert(
            .init(items: snapshot, ownedChangeCount: ownedChangeCount),
            for: transaction.id
        )
        guard writeObjects(pasteboard, [lazyDictatedItem(text, for: transaction)]) else {
            _ = transactions.take(transaction.id)
            do {
                try restoreSnapshot(snapshot, to: pasteboard, ownedChangeCount: ownedChangeCount)
            } catch {
                throw TextInsertionError.clipboardRestoreFailed
            }
            throw TextInsertionError.clipboardWriteFailed
        }
        return transaction
    }

    public func firstRead(of transaction: PasteboardTransaction) -> ContinuousClock.Instant? {
        transactions.firstRead(transaction.id)
    }

    public func stillHolds(_ transaction: PasteboardTransaction) -> Bool {
        NSPasteboard(name: NSPasteboard.Name(name)).changeCount == transactions.ownedChangeCount(transaction.id)
    }

    /// Explicit Copy command: the user himself allowed to replace the clipboard, but
    /// The dictation should still not go to Universal Clipboard or history.
    public func copyHostOnly(_ text: String) throws {
        try write(text, to: NSPasteboard(name: NSPasteboard.Name(name)))
    }

    public func restore(_ transaction: PasteboardTransaction) throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        // `take` simultaneously clears the sensitive snapshot from memory - even
        // when ownership is already lost and nothing can be restored.
        switch transactions.take(transaction.id) {
        case let .snapshot(snapshot):
            try restoreSnapshot(
                snapshot.items,
                to: pasteboard,
                ownedChangeCount: snapshot.ownedChangeCount
            )
        case let .expired(ownedChangeCount):
            // Privacy budget has already erased the person's previous content. If a person
            // I have since copied mine - there is nothing to restore and this is not an error.
            guard pasteboard.changeCount == ownedChangeCount else { return }
            // Clipboard is still ours: it contains dictation. You can't leave her
            // and “success” here would be a silent loss of the person’s contents.
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            throw TextInsertionError.clipboardRestoreFailed
        case .missing:
            return
        }
    }

    private func materializeSnapshot(
        from pasteboard: NSPasteboard
    ) -> [[NSPasteboard.PasteboardType: Data]] {
        var result: [[NSPasteboard.PasteboardType: Data]] = []

        for item in pasteboard.pasteboardItems ?? [] {
            var values: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                // Clipboard metadata such as ConcealedType is data like any other type.
                // It must never block dictation. Lazy file promises may not materialize
                // outside a drag session; preserve every representation that is available.
                if let data = item.data(forType: type) { values[type] = data }
            }
            if !values.isEmpty { result.append(values) }
        }
        return result
    }

    private func write(_ text: String, to pasteboard: NSPasteboard) throws {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard writeObjects(pasteboard, [dictatedItem(text)]) else {
            throw TextInsertionError.clipboardWriteFailed
        }
    }

    private func dictatedItem(_ text: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        markDoNotKeep(item)
        return item
    }

    /// The paste's item: the text is handed out on demand, so the first read is
    /// a receipt. The markers stay eager - a clipboard manager decides from
    /// them without asking for the text.
    private func lazyDictatedItem(
        _ text: String,
        for transaction: PasteboardTransaction
    ) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        let provider = DictationDataProvider(text: text, id: transaction.id, transactions: transactions)
        item.setDataProvider(provider, forTypes: [.string])
        markDoNotKeep(item)
        return item
    }

    private func markDoNotKeep(_ item: NSPasteboardItem) {
        item.setString("", forType: Self.transientType)
        item.setString("", forType: Self.concealedType)
        item.setString("", forType: Self.autoGeneratedType)
    }

    private func restoreSnapshot(
        _ snapshot: [[NSPasteboard.PasteboardType: Data]],
        to pasteboard: NSPasteboard,
        ownedChangeCount: Int
    ) throws {
        guard pasteboard.changeCount == ownedChangeCount else { return }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard !snapshot.isEmpty else { return }
        let restored = snapshot.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        guard writeObjects(pasteboard, restored) else {
            throw TextInsertionError.clipboardWriteFailed
        }
    }
}

// MARK: - System edges

/// Everything that the insert asks the system and does with it.
///
/// Behind the protocol - because the real answers depend on what the person
/// doing at the computer right now: is the password field open, what keys
/// clamped, whether the application is alive, where we are aiming.
public protocol InputSystem: Sendable {
    /// Secure input: a password field, a terminal with keyboard protection, a
    /// password manager. The system keeps other apps from reading the keyboard
    /// then. A posted ⌘V still lands (measured on macOS 27), so this is asked
    /// only after a paste nobody read, to choose what to offer.
    var isSecureInputEnabled: Bool { get }
    var isAccessibilityTrusted: Bool { get }
    func frontmostApplication() -> TargetApplication?
    /// How long ago the person last clicked, in seconds.
    func secondsSinceAClick() -> TimeInterval
    /// How long ago a key was last pressed, by the person or by Ramble, in seconds.
    func secondsSinceAKey() -> TimeInterval
    /// The same with the field that has the keyboard there, already read.
    func placeInFront() async -> TargetApplication?
    /// Which modifiers are clamped right now.
    func heldModifiers() -> CGEventFlags
    /// Return focus to the application. `false` - the application no longer exists.
    func activate(_ target: TargetApplication) async -> Bool
    /// The key that types "v" with ⌘ held in the layout in use right now.
    func pasteKeyCode() async -> CGKeyCode
    /// The same for "z".
    func undoKeyCode() async -> CGKeyCode
    /// Press a key the way a keyboard does: the system delivers it to the key
    /// window, panels included (Spotlight, Raycast), which a post to a process
    /// would miss. ⌘V and Return take this one route, so a dictation never
    /// splits between two windows; the caller checks the target is still in
    /// front right before each press. Our own key monitors see the press too,
    /// and pass over it as this process's.
    func post(keyCode: CGKeyCode, flags: CGEventFlags) throws
    /// The keys that type a text, with the layout in use right now.
    func typedKeys(for text: String) async -> [TypedKey]
    /// Press one of them, and Shift around it as a key of its own.
    func type(_ key: TypedKey) async throws
}

extension InputSystem {
    public func secondsSinceAClick() -> TimeInterval { .infinity }

    public func secondsSinceAKey() -> TimeInterval { .infinity }

    public func undoKeyCode() async -> CGKeyCode { CGKeyCode(kVK_ANSI_Z) }

    public func placeInFront() async -> TargetApplication? { frontmostApplication() }
}

public struct SystemInput: InputSystem {
    private let ownKeys = OwnKeys()

    public init() {}

    public var isSecureInputEnabled: Bool { IsSecureEventInputEnabled() }
    public var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    public func frontmostApplication() -> TargetApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return TargetApplication(
            bundleIdentifier: app.bundleIdentifier,
            processIdentifier: app.processIdentifier,
            localizedName: app.localizedName
        )
    }

    /// The button coming up counts too: that is when the Dock opens an
    /// application.
    public func secondsSinceAClick() -> TimeInterval {
        [CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }

    public func secondsSinceAKey() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    public func placeInFront() async -> TargetApplication? {
        guard let app = frontmostApplication() else { return nil }
        return await app.guardingFocusNow()
    }

    public func heldModifiers() -> CGEventFlags {
        ownKeys.withoutThem(
            CGEventSource.flagsState(.combinedSessionState),
            at: ProcessInfo.processInfo.systemUptime,
            sinceAModifierChanged: CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: .flagsChanged
            )
        )
    }

    public func activate(_ target: TargetApplication) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: target.processIdentifier),
              target.bundleIdentifier == nil || app.bundleIdentifier == target.bundleIdentifier else {
            return false
        }
        guard !app.isActive else { return true }

        app.activate()
        // A short pause: switching focus is not instantaneous, but pressing,
        // sent ahead of time will go to the wrong place.
        do {
            try await Task.sleep(for: .milliseconds(120))
            guard !isInFront(app) else { return true }
            // Since macOS 14 an app may only ask, and the system may let the
            // one in front stay. Accessibility does not ask.
            let element = AXUIElementCreateApplication(target.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.2)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<40 where !isInFront(app) { try await Task.sleep(for: .milliseconds(10)) }
        } catch {
            return false
        }
        return true
    }

    private func isInFront(_ app: NSRunningApplication) -> Bool {
        frontmostApplication()?.processIdentifier == app.processIdentifier
    }

    public func pasteKeyCode() async -> CGKeyCode {
        // Text Input Sources are main-thread API on older systems.
        await MainActor.run { PasteKey.current() }
    }

    public func undoKeyCode() async -> CGKeyCode {
        await MainActor.run { PasteKey.current(for: "z", ansi: CGKeyCode(kVK_ANSI_Z)) }
    }

    public func post(keyCode: CGKeyCode, flags: CGEventFlags) throws {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            throw TextInsertionError.targetUnavailable
        }

        keyDown.flags = flags
        keyUp.flags = flags
        ownKeys.note(flags, at: ProcessInfo.processInfo.systemUptime)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    public func typedKeys(for text: String) async -> [TypedKey] {
        let places = await MainActor.run { TypedKey.currentPlaces() }
        return TypedKey.keys(for: text, places: places)
    }

    public func type(_ key: TypedKey) async throws {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: false)
        else {
            throw TextInsertionError.targetUnavailable
        }
        if let text = key.text {
            let units = Array(text.utf16)
            keyDown.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            keyUp.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        var events = [keyDown, keyUp]
        if key.shift {
            let shiftKey = CGKeyCode(kVK_Shift)
            guard let shiftDown = CGEvent(keyboardEventSource: source, virtualKey: shiftKey, keyDown: true),
                  let shiftUp = CGEvent(keyboardEventSource: source, virtualKey: shiftKey, keyDown: false)
            else {
                throw TextInsertionError.targetUnavailable
            }
            shiftDown.type = .flagsChanged
            shiftUp.type = .flagsChanged
            events = [shiftDown, keyDown, keyUp, shiftUp]
        }
        for event in events {
            event.flags = key.shift && event !== events.last ? .maskShift : []
            event.post(tap: .cghidEventTap)
            // A key that went down has to come up, so a cancelled task finishes
            // this one; the caller asks before the next.
            try? await Task.sleep(for: Self.typingPause)
        }
    }

    /// Between two events of a typed text, for a client that sends each one on
    /// to another computer.
    static let typingPause = Duration.milliseconds(4)
}

/// The modifiers of our own last keys.
///
/// Our ⌘V leaves Command in the system's record of what is held, until the
/// person next touches a key or the mouse. Two dictations said one after the
/// other are pasted with nothing in between, so the second one waited for a
/// Command nobody held, and its words did not land.
final class OwnKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (flags: CGEventFlags, at: TimeInterval)?

    func note(_ flags: CGEventFlags, at now: TimeInterval) {
        lock.withLock { last = (flags, now) }
    }

    /// Nothing the person holds is lost here: they held none of these when the
    /// keys were sent, which is what the wait before each paste is for.
    func withoutThem(
        _ held: CGEventFlags, at now: TimeInterval, sinceAModifierChanged since: TimeInterval
    ) -> CGEventFlags {
        guard let own = lock.withLock({ last }), since > now - own.at else { return held }
        return held.subtracting(own.flags)
    }
}

/// One key of a text that is typed instead of pasted.
public struct TypedKey: Sendable, Equatable {
    /// Where the key is. A remote desktop that forwards positions rather than
    /// characters goes by this alone.
    public let keyCode: CGKeyCode
    public let shift: Bool
    /// What it types whatever the layout says; `nil` leaves it to the key.
    public let text: String?

    public struct Place: Sendable, Equatable {
        public let keyCode: CGKeyCode
        public let shift: Bool
    }

    /// Takes away the character before the cursor.
    static let erase = TypedKey(keyCode: CGKeyCode(kVK_Delete), shift: false, text: nil)

    /// One key for each Unicode scalar. A scalar the layout does not have still
    /// goes out as itself, on the first key. A line break is ⇧Return: Return
    /// alone sends the message in most chats.
    static func keys(for text: String, places: [String: Place]) -> [TypedKey] {
        text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.map { scalar in
            if scalar == "\n" || scalar == "\r" {
                return TypedKey(keyCode: CGKeyCode(kVK_Return), shift: true, text: nil)
            }
            let place = places[String(scalar)]
            return TypedKey(keyCode: place?.keyCode ?? 0, shift: place?.shift ?? false, text: String(scalar))
        }
    }

    /// Where each character of a layout is, plain keys before shifted ones.
    /// The number pad is left out: what it types depends on Num Lock over there.
    static func places(in layoutData: CFData) -> [String: Place] {
        var places: [String: Place] = [:]
        for shift in [false, true] {
            let characterFor = PasteKey.characters(in: layoutData, holding: shift ? shiftKey : 0)
            for keyCode in CGKeyCode(0)...CGKeyCode(kVK_ANSI_Grave) {
                guard let character = characterFor(keyCode), places[character] == nil else { continue }
                places[character] = Place(keyCode: keyCode, shift: shift)
            }
        }
        return places
    }

    @MainActor
    static func currentPlaces() -> [String: Place] {
        PasteKey.currentLayoutData().map(places(in:)) ?? [:]
    }
}

/// Apps that show the screen of another computer.
///
/// Their client learns about modifiers from the modifier keys themselves and
/// misses the ⌘ of a posted ⌘V, so the field over there gets a bare "v"
/// (issue 236). It also reads the clipboard on its own to carry it across, so
/// a read is no receipt. Typed text does arrive.
enum RemoteDesktop {
    private static let clients: Set<String> = ["com.microsoft.rdc.macos", "com.microsoft.windowsapp"]

    static func isShown(by target: TargetApplication?) -> Bool {
        target?.bundleIdentifier.map(clients.contains) ?? false
    }
}

/// Which key pastes.
///
/// ⌘V is a character shortcut, not a key position. The ANSI V key types ⌘K on
/// Dvorak and ⌘C - copy instead of paste - on Turkish F. So the paste uses the
/// key that types "v" with ⌘ held in the current layout, and the ANSI V key
/// when no key does.
enum PasteKey {
    static func keyCode(
        for letter: String = "v", ansi: CGKeyCode = CGKeyCode(kVK_ANSI_V), translating characterFor: (CGKeyCode) -> String?
    ) -> CGKeyCode {
        if characterFor(ansi) == letter { return ansi }
        return (0..<128).map { CGKeyCode($0) }.first { characterFor($0) == letter } ?? ansi
    }

    /// What each key types with ⌘ held, or other modifiers, from a layout's
    /// `uchr` data.
    static func characters(in layoutData: CFData, holding modifiers: Int = cmdKey) -> (CGKeyCode) -> String? {
        { keyCode in
            guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDown),
                UInt32((modifiers >> 8) & 0xFF),
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: characters, count: length)
        }
    }

    @MainActor
    static func current(for letter: String = "v", ansi: CGKeyCode = CGKeyCode(kVK_ANSI_V)) -> CGKeyCode {
        guard let layoutData = currentLayoutData() else { return ansi }
        return keyCode(for: letter, ansi: ansi, translating: characters(in: layoutData))
    }

    @MainActor
    static func currentLayoutData() -> CFData? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
    }
}

// MARK: - Insert

/// Carries a restore that failed after the paste landed to whoever can show it.
///
/// The words are in the target, so the insertion succeeded and must be reported
/// as one: the controller then keeps it as the last dictation, learns from it,
/// and presses Return for "Send it.". What failed is putting the person's own
/// clipboard back, and that is said on the side, never swallowed.
///
/// `TextInserter` is a value type built before `AppState` exists, so a callback
/// assigned afterwards would land on a copy and never fire. A reference handed
/// in at construction closes that gap honestly.
public final class ClipboardRestoreReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    public init() {}

    public func onFailure(_ handler: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
    }

    func report() {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        handler?()
    }
}

/// Process-wide ownership of the clipboard + synthetic-event transaction:
/// write, ⌘V, the wait for the target to read, and the restore.
///
/// Controller deadlines may abandon a synchronous WindowServer call, but the
/// call itself can still return later. Until it does, changing the clipboard
/// for another dictation would let the old Cmd+V consume the new text (or the
/// user's restored clipboard). The lane therefore remains owned by the real
/// operation, not by the controller's bounded waiter. Later insertions fail
/// fast and keep their recognized text in recovery instead of corrupting two
/// applications at once.
final class TextInsertionLane: @unchecked Sendable {
    static let shared = TextInsertionLane()

    private let lock = NSLock()
    private var isOwned = false
    private var pressedAgain = false

    func tryAcquire() -> Bool {
        lock.withLock {
            guard !isOwned else { return false }
            isOwned = true
            pressedAgain = false
            return true
        }
    }

    /// The person pressed the dictation key during the current transaction.
    /// A press with no transaction under way belongs to nothing.
    func notePressedAgain() {
        lock.withLock { if isOwned { pressedAgain = true } }
    }

    var wasPressedAgain: Bool { lock.withLock { pressedAgain } }

    func release() {
        lock.withLock {
            assert(isOwned, "only the owner can release this lane")
            isOwned = false
        }
    }
}

/// Ramble has another window come forward, writes in it and goes back.
///
/// A press of the key in that moment is meant for the window the person was
/// looking at, and gets it back. Without this it took the window in front, and
/// the second dictation landed after the first one.
///
/// Read on the way of the key: a lock, and no question to the system. So two
/// windows of one application are not told apart here, and somebody who opens
/// a third one of it in that moment counts as still being in theirs.
public final class WritingVisit: @unchecked Sendable {
    /// How long after its last step a visit still counts. The way back may be
    /// reported late, and one that was given up has no way back at all.
    static let grace = Duration.milliseconds(500)

    private struct Stay {
        let window: TargetApplication
        let from: TargetApplication
        var hasArrived = false
    }

    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var stay: Stay?
    private var steps = 0
    private var lastStepAt: ContinuousClock.Instant

    public convenience init() { self.init(now: { .now }) }

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now
        lastStepAt = now()
    }

    /// The place to write for, if `front` is only there because of Ramble.
    func placeOfThePerson(whileInFront front: TargetApplication) -> TargetApplication? {
        lock.withLock {
            guard let stay, front.isSameApplication(as: stay.window),
                  steps > 0 || now() < lastStepAt + Self.grace else { return nil }
            return stay.from
        }
    }

    /// Before anything is asked to come forward.
    func begin(in window: TargetApplication, from: TargetApplication) {
        lock.withLock { stay = Stay(window: window, from: from) }
    }

    /// Whoever comes to the front after the window written in ends the visit:
    /// the way back, or a person who has gone on.
    func cameToTheFront(_ application: TargetApplication) {
        lock.withLock {
            guard let stay else { return }
            if application.isSameApplication(as: stay.window) {
                self.stay?.hasArrived = true
            } else if stay.hasArrived {
                self.stay = nil
            }
        }
    }

    /// The words, the Return and the way back are steps of one visit.
    func stepBegan() { lock.withLock { steps += 1 } }

    func stepEnded() {
        lock.withLock {
            steps -= 1
            lastStepAt = now()
        }
    }

    /// New words begin where the person is.
    func forget() { lock.withLock { stay = nil } }
}

/// The words right before the cursor, as long as nothing but Ramble has written there.
///
/// Known only because Ramble put them there: no field is read for it. Any key but the space bar, a click or
/// another field ends it, and then the words are forgotten. They are never kept anywhere but in memory.
public final class WordsBefore: @unchecked Sendable {
    private struct Written {
        var text: String
        let target: TargetApplication
        let pastedAt: ContinuousClock.Instant
        /// The last key that is known: Ramble's own, or a space of the person.
        var lastKeyAt: ContinuousClock.Instant
    }

    /// macOS counts our own ⌘V as a key, a moment after it was pressed.
    private static let ownKeyIsCounted = Duration.milliseconds(100)
    /// More than anybody says again.
    private static let most = 2_000

    private let lock = NSLock()
    private var written: Written?

    public init() {}

    /// What stands there, or nil when somebody may have changed it or moved the cursor.
    func text(in target: TargetApplication, _ system: any InputSystem) async -> String? {
        guard let written = lock.withLock({ written }) else { return nil }
        guard target.isSameApplication(as: written.target),
              system.secondsSinceAKey() >= written.lastKeyAt.duration(to: .now) / .seconds(1),
              system.secondsSinceAClick() >= written.pastedAt.duration(to: .now) / .seconds(1),
              await written.target.hasOriginalFocus?() ?? true else { return nil }
        return written.text
    }

    func note(_ text: String, in target: TargetApplication, at pastedAt: ContinuousClock.Instant) {
        lock.withLock {
            written = Written(
                text: String(text.suffix(Self.most)), target: target, pastedAt: pastedAt,
                lastKeyAt: pastedAt + Self.ownKeyIsCounted
            )
        }
    }

    /// The person pressed a key. Where dictations don't end with a space, many people type one before the next.
    public func hear(aSpace: Bool) {
        guard aSpace else { return forget() }
        lock.withLock {
            written?.text += " "
            written?.lastKeyAt = .now
        }
    }

    func forget() { lock.withLock { written = nil } }
}

extension TargetApplication {
    /// A process identifier can be reused after the original app exits.
    func isSameApplication(as other: TargetApplication) -> Bool {
        processIdentifier == other.processIdentifier
            && (other.bundleIdentifier == nil || bundleIdentifier == other.bundleIdentifier)
    }
}

/// Insert recognized text into the active application.
///
/// Works via the clipboard and synthetic pressing ⌘V: this is the only one
/// a way to insert text into an arbitrary application without knowing its device.
/// A remote desktop loses that ⌘, so there the text is typed.
public struct TextInserter: TextInserting {
    /// Modifiers, the release of which we wait for before ⌘V.
    ///
    /// Otherwise, ⌘V will mix with the held modifier and turn into someone else's
    /// combination - for example, in Fn+⌘V, which the application will understand completely differently.
    ///
    /// Fn is required in the list: it is a hotkey available in the settings, and
    /// without it, the wait would end while the key is still held.
    public static let watchedModifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
    ]

    /// How long to wait for release and in what steps.
    static let releasePollLimit = 50
    static let releasePollInterval = Duration.milliseconds(10)

    /// A window has the keyboard at the click that brings it forward, and the
    /// system tells who is in front a moment later. A ⌘V sent in between lands
    /// in the window that was clicked. The same moment as for a press of the
    /// key, `ActiveApplicationSnapshot.reportedLate`.
    static let clickIsReported: TimeInterval = 0.25
    /// After a click so long ago the report may still wait for our main thread,
    /// which hears it only when it has a turn.
    static let clickIsHeard: TimeInterval = 2
    /// Whoever goes on clicking this long gets the words kept, not written.
    static let clickingLimit = Duration.seconds(1)

    /// The person's clipboard comes back this long after the target's read.
    /// On 29 of 31 real takes the paste's own reads (Chromium asks for several
    /// types) ended within 9 ms of the first. The other two were the app
    /// looking at the clipboard again later (ChatGPT at +961 ms, Claude
    /// polling), not the paste.
    static let readQuiet = Duration.milliseconds(50)
    /// ...and never sooner than this after ⌘V: the slowest first read on those
    /// 31 takes came at 149 ms (p50 23 ms). A read cannot say which application
    /// made it, so a clipboard watcher that reads first must not take the text
    /// away from a target that is about to.
    static let readFloor = Duration.milliseconds(250)
    /// No read by then means nothing was pasted.
    ///
    /// Measured across 446 real pastes: p50 21 ms, p95 104 ms, 98.4% within
    /// 273 ms, slowest real paste 398 ms. Waiting 3 s left the user staring at
    /// nothing when no text field was focused and let background clipboard
    /// pollers (ChatGPT/Claude polling every 0.5–1 s) steal the read receipt.
    static let readLimit = Duration.milliseconds(700)
    static let readPollInterval = Duration.milliseconds(5)
    /// How long our main thread may take, after the limit, to serve a read
    /// that waits for it. The limit, this turn, the quiet moment and the
    /// restore stay inside both budgets: the clipboard snapshot's five seconds,
    /// and the caller's insertion deadline, which also spends up to 1.6 s
    /// before ⌘V bringing the target forward and waiting for the modifiers.
    static let mainThreadTurnLimit = Duration.seconds(1)
    /// How long a caller may wait for an insertion: the read limit and the
    /// main thread's turn after it, plus room to bring the target forward and
    /// release the modifiers before ⌘V.
    public static let insertionDeadline = readLimit + .seconds(3)

    private let system: any InputSystem
    private let pasteboard: any DictationPasteboard
    private let readQuiet: Duration
    private let readFloor: Duration
    private let readLimit: Duration
    private let restoreReporter: ClipboardRestoreReporter?
    private let operationLane: TextInsertionLane
    private let visit: WritingVisit
    private let before: WordsBefore
    var currentSendItPolicy: (@Sendable () -> SendItTargetPolicy)?

    public init(
        system: any InputSystem = SystemInput(),
        pasteboard: any DictationPasteboard = HostOnlyPasteboard(),
        restoreReporter: ClipboardRestoreReporter? = nil,
        visit: WritingVisit = WritingVisit(),
        before: WordsBefore = WordsBefore()
    ) {
        self.init(
            system: system,
            pasteboard: pasteboard,
            restoreReporter: restoreReporter,
            operationLane: .shared,
            visit: visit,
            before: before
        )
    }

    init(
        system: any InputSystem,
        pasteboard: any DictationPasteboard,
        readQuiet: Duration = Self.readQuiet,
        readFloor: Duration = Self.readFloor,
        readLimit: Duration = Self.readLimit,
        restoreReporter: ClipboardRestoreReporter? = nil,
        operationLane: TextInsertionLane,
        visit: WritingVisit = WritingVisit(),
        before: WordsBefore = WordsBefore()
    ) {
        self.system = system
        self.pasteboard = pasteboard
        self.readQuiet = readQuiet
        self.readFloor = readFloor
        self.readLimit = readLimit
        self.restoreReporter = restoreReporter
        self.operationLane = operationLane
        self.visit = visit
        self.before = before
    }

    public func frontmostApplication() -> TargetApplication? {
        system.frontmostApplication()
    }

    /// A wrapper over a single implementation.
    ///
    /// There is exactly one body. The two bodies would separate, and the speed display would show
    /// the path that the product does not take.
    public func insert(_ text: String, into target: TargetApplication?) async throws {
        let marks = try await insertReportingMarks(text, into: target)
        if let lookedAt = marks.lookedAt { await goBack(to: lookedAt, from: target) }
    }

    public func insertReportingMarks(
        _ text: String,
        into target: TargetApplication?
    ) async throws -> InsertionMarks {
        try await insert(text, into: target, mayGoOn: false)
    }

    public func insertGoingOn(_ text: String, into target: TargetApplication?) async throws -> InsertionMarks {
        try await insert(text, into: target, mayGoOn: true)
    }

    public func forgetTheWordsBefore() { before.forget() }

    private func insert(
        _ text: String, into target: TargetApplication?, mayGoOn: Bool
    ) async throws -> InsertionMarks {
        try Task.checkCancellation()
        guard !text.isEmpty else { return InsertionMarks() }
        guard let target else { throw TextInsertionError.targetUnavailable }
        guard operationLane.tryAcquire() else {
            throw TextInsertionError.insertionInProgress
        }
        defer { operationLane.release() }
        visit.forget()
        visit.stepBegan()
        defer { visit.stepEnded() }

        // Protected typing (secure input) is no reason to hold back. It keeps
        // other apps from watching the keyboard; it does not stop a posted
        // ⌘V. Measured on macOS 27 with a text field in front: the paste
        // landed with secure input held by another process, by the app in
        // front, and with a password field focused. This code used to refuse
        // on the opposite belief, and every take failed for as long as some
        // app forgot to let go after a password. The read below says whether
        // the paste landed, protected or not.
        guard system.isAccessibilityTrusted else {
            throw TextInsertionError.accessibilityPermissionDenied
        }

        // Return focus BEFORE writing to the buffer. If the application is no longer available, continue
        // you can’t go, and the buffer has not yet been touched at this moment: otherwise the person
        // would lose what was copied where the pasting did not take place anyway.
        var lookedAt: TargetApplication?
        do {
            try await bringForward(target, leaving: &lookedAt)
            // What a remote desktop shows is another computer's, and nobody knows what stands there.
            let isRemote = RemoteDesktop.isShown(by: target)
            let there = isRemote ? nil : await before.text(in: target, system)
            let again = mayGoOn ? there.flatMap { BegunAgain(text, after: $0) } : nil
            before.forget()
            var marks = try await write(again?.rest ?? text, into: target, erasing: again?.erasing ?? 0)
            if !isRemote {
                let kept = String((there ?? "").dropLast(again?.erasing ?? 0))
                before.note(kept + (again?.rest ?? text), in: target, at: marks.pasteDispatchedAt ?? .now)
            }
            marks.rest = again?.rest
            marks.lookedAt = lookedAt
            return marks
        } catch {
            if let lookedAt { await goBack(to: lookedAt, from: target) }
            throw error
        }
    }

    /// Paste, or type, into a target that is in front.
    /// - Parameter erasing: How many characters before the cursor go first. Ramble put them there.
    private func write(
        _ text: String, into target: TargetApplication, erasing: Int = 0
    ) async throws -> InsertionMarks {
        try Task.checkCancellation()
        try validateAccessibility()
        if RemoteDesktop.isShown(by: target) { return try await type(text, into: target) }
        // Read once the target is in front: the layout follows the document.
        let pasteKey = await system.pasteKeyCode()
        try Task.checkCancellation()

        var transaction = try pasteboard.beginHostOnlyWrite(text)
        let pasteDispatchedAt: ContinuousClock.Instant
        do {
            // If a bounded controller wait expired while a synchronous
            // pasteboard call was blocked, restore rather than dispatching a
            // late paste into a session that has already returned to idle.
            try Task.checkCancellation()
            var hasWrittenAgain = false
            repeat {
                if !pasteboard.stillHolds(transaction) {
                    // Another application has copied since, and ⌘V would paste
                    // that. Write once more over it: its copy is then what
                    // comes back after the paste.
                    guard !hasWrittenAgain else { throw TextInsertionError.clipboardWriteFailed }
                    hasWrittenAgain = true
                    try pasteboard.restore(transaction)
                    // A copy is a clear and then a write. Let it finish.
                    try await Task.sleep(for: Self.readQuiet)
                    transaction = try pasteboard.beginHostOnlyWrite(text)
                }
                try await waitUntilClicksAreReported()
                try await waitForModifiersRelease()
                try Task.checkCancellation()
                // The last check is performed after changing the clipboard and directly
                // before an irreversible event Cmd+V.
                try await validateTarget(target)
                try validateAccessibility()
                try Task.checkCancellation()
            } while system.secondsSinceAClick() < Self.clickIsReported || !pasteboard.stillHolds(transaction)
            for _ in 0..<erasing { try await system.type(.erase) }
            try system.post(keyCode: pasteKey, flags: .maskCommand)
            // Header: from now on, the text is in someone else's window.
            // Everything further is buffer protection, and it is not speed.
            pasteDispatchedAt = .now
        } catch {
            do {
                try pasteboard.restore(transaction)
            } catch {
                throw TextInsertionError.clipboardRestoreFailed
            }
            throw error
        }

        // The dictation stays on the board until the target has read it; then
        // the person's clipboard comes back. Both happen before returning: the
        // target's read is served from our main thread, so nothing the caller
        // does on the main actor next may run before it.
        let wasCancelled = await waitForTheRead(of: transaction, pastedAt: pasteDispatchedAt)
        var restoredAt: ContinuousClock.Instant?
        do {
            try pasteboard.restore(transaction)
            restoredAt = .now
        } catch {
            restoredAt = nil
        }
        // Asked after the restore, which closes the receipt: a read that slipped
        // in just before it still counts, and none can come later.
        guard let firstReadAt = pasteboard.firstRead(of: transaction) else {
            if restoredAt == nil { throw TextInsertionError.clipboardRestoreFailed }
            if wasCancelled { throw CancellationError() }
            // ⌘V went out and nobody read the board. With typing protected
            // that may be why on some macOS, and either way the person's own
            // ⌘V gets through, so the report lets the app offer a copy.
            throw system.isSecureInputEnabled
                ? TextInsertionError.secureInputActive
                : TextInsertionError.pasteNotRead
        }
        if restoredAt == nil {
            restoreReporter?.report()
        }
        return InsertionMarks(
            pasteDispatchedAt: pasteDispatchedAt,
            clipboardRestoredAt: restoredAt,
            firstReadAt: firstReadAt
        )
    }

    public func endTheReadWait() {
        operationLane.notePressedAgain()
    }

    /// Twice what typing a letter takes: Shift down, the key, Shift up, with a
    /// pause after each.
    static let typedLetterLimit = SystemInput.typingPause * 8

    public func extraTime(for text: String, into target: TargetApplication?) -> Duration {
        RemoteDesktop.isShown(by: target) ? Self.typedLetterLimit * text.unicodeScalars.count : .zero
    }

    /// Type the text key by key. The clipboard is not touched.
    ///
    /// Every key goes to whatever is in front, so each one asks first: a
    /// person who switched away gets no letters in the other window, and the
    /// whole text waits for them. A modifier they hold would turn the letters
    /// into shortcuts, so typing waits for that too.
    private func type(_ text: String, into target: TargetApplication) async throws -> InsertionMarks {
        let keys = await system.typedKeys(for: text)
        try await waitUntilClicksAreReported()
        try await waitForModifiersRelease()
        try await validateTarget(target)
        for key in keys {
            try Task.checkCancellation()
            if !system.heldModifiers().intersection(Self.modifiersOfShortcuts).isEmpty {
                try await waitForModifiersRelease()
            }
            if system.secondsSinceAClick() < Self.clickIsReported { try await waitUntilClicksAreReported() }
            guard isInFront(target) else { throw TextInsertionError.targetChanged }
            try await system.type(key)
        }
        return InsertionMarks(pasteDispatchedAt: .now)
    }

    /// Without Shift, which typing presses itself.
    private static let modifiersOfShortcuts = watchedModifiers.subtracting(.maskShift)

    public func pressReturn() async throws {
        try await pressReturn(into: nil)
    }

    public func pressReturn(into target: TargetApplication?) async throws {
        try Task.checkCancellation()
        guard operationLane.tryAcquire() else {
            throw TextInsertionError.insertionInProgress
        }
        defer { operationLane.release() }
        visit.stepBegan()
        defer { visit.stepEnded() }
        try validateAccessibility()
        // Return goes where the paste went, and only while the dictation's
        // application is still in front: it is irreversible.
        if let target {
            try await waitUntilClicksAreReported()
            try await validateTarget(target)
        }
        // The paste may have waited for the receiving app. A later opt-out
        // cancels only submission. Never repeat a paste or invent a new Return.
        if let currentSendItPolicy, !currentSendItPolicy().isEnabled(for: target) { return }
        try Task.checkCancellation()
        before.forget()
        try system.post(keyCode: CGKeyCode(kVK_Return), flags: [])
    }

    public func hasTyped(since writtenAt: ContinuousClock.Instant) -> Bool {
        system.secondsSinceAKey() < writtenAt.duration(to: .now) / .seconds(1)
    }

    /// Nothing is brought forward: whoever has gone somewhere else meanwhile stays there.
    public func takeBack(from target: TargetApplication?, writtenAt: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        guard let target else { throw TextInsertionError.targetUnavailable }
        guard operationLane.tryAcquire() else { throw TextInsertionError.insertionInProgress }
        defer { operationLane.release() }
        try validateAccessibility()
        let undoKey = await system.undoKeyCode()
        try await waitUntilClicksAreReported()
        try await waitForModifiersRelease()
        try await validateTarget(target)
        guard !hasTyped(since: writtenAt) else { throw TextInsertionError.targetChanged }
        before.forget()
        try system.post(keyCode: undoKey, flags: .maskCommand)
    }

    /// Bring the place where the dictation began to the front. `lookedAt` is the
    /// place the person was looking at, if it was another one.
    ///
    /// The application could be closed while recognition was in progress. Insert "somewhere"
    /// in this case it is impossible: there is now an arbitrary window ahead - up to someone else's
    /// password fields, and what was dictated would go there.
    private func bringForward(
        _ target: TargetApplication, leaving lookedAt: inout TargetApplication?
    ) async throws {
        try await waitUntilClicksAreReported()
        if !isInFront(target) { lookedAt = await setOut(for: target) }
        guard await system.activate(target) else {
            throw TextInsertionError.targetUnavailable
        }
        do {
            try await validateTarget(target)
        } catch {
            // The right application, with another window in front.
            guard let raiseWindow = target.raiseWindow, isInFront(target) else { throw error }
            if lookedAt == nil { lookedAt = await setOut(for: target) }
            await raiseWindow()
            try await validateTarget(target)
        }
    }

    /// Where the person is, remembered before anything moves.
    private func setOut(for target: TargetApplication) async -> TargetApplication? {
        guard let place = await system.placeInFront() else { return nil }
        visit.begin(in: target, from: place)
        return place
    }

    /// Only from the target: a person who has gone somewhere else meanwhile
    /// stays there.
    public func goBack(to lookedAt: TargetApplication, from target: TargetApplication?) async {
        visit.stepBegan()
        defer { visit.stepEnded() }
        guard let target, isInFront(target), await system.activate(lookedAt) else { return }
        if let matches = lookedAt.hasOriginalFocus, !(await matches()) { await lookedAt.raiseWindow?() }
    }

    private func validateTarget(_ target: TargetApplication) async throws {
        // Check the app last. It can change during the field check.
        if let matches = target.hasOriginalFocus, !(await matches()) {
            throw TextInsertionError.targetChanged
        }
        guard isInFront(target) else { throw TextInsertionError.targetChanged }
    }

    private func isInFront(_ target: TargetApplication) -> Bool {
        system.frontmostApplication()?.isSameApplication(as: target) ?? false
    }

    private func validateAccessibility() throws {
        guard system.isAccessibilityTrusted else {
            throw TextInsertionError.accessibilityPermissionDenied
        }
    }

    /// Wait until the target has read the paste, or until the limit says
    /// nobody will. Returns whether cancellation cut the wait short.
    ///
    /// One rule for every read: a quiet moment after it, and never before the
    /// floor. A read before ⌘V, or one by a clipboard watcher just after it,
    /// then costs at most the floor - never a false alarm, and never the text
    /// taken away from a target that reads within the floor, as every real
    /// one has. A target slower than that, behind such a watcher, would read
    /// the person's clipboard: the price of not holding every paste longer.
    ///
    /// A press of the dictation key brings the limit down to the floor:
    /// nothing has appeared and the person is trying again, while every real
    /// application has read well within it.
    ///
    /// The read is served on our main thread. If that thread was busy, the
    /// target's read is still waiting for it at the limit, and the restore
    /// would hand it the person's clipboard. So nobody has read only once the
    /// main thread has had a turn after the limit, and a quiet moment after it.
    /// A main thread still busy after `mainThreadTurnLimit` gets no longer:
    /// waiting it out would outlive the clipboard snapshot, and the person's
    /// clipboard would be lost with nobody left to say so.
    private func waitForTheRead(
        of transaction: PasteboardTransaction,
        pastedAt: ContinuousClock.Instant
    ) async -> Bool {
        var turn: MainThreadTurn?
        while true {
            let now = ContinuousClock.now
            if let read = pasteboard.firstRead(of: transaction) {
                if now >= max(read + readQuiet, pastedAt + readFloor) { return false }
            } else if let turn {
                if let free = turn.cameAt {
                    if now >= free + readQuiet { return false }
                } else if now >= turn.askedAt + Self.mainThreadTurnLimit {
                    return false
                }
            } else if now >= pastedAt + (operationLane.wasPressedAgain ? readFloor : readLimit) {
                turn = MainThreadTurn()
                continue
            }
            do {
                try await Task.sleep(for: Self.readPollInterval)
            } catch {
                return true
            }
        }
    }

    /// Command that comes up may be the end of ⌘Tab: the other application is
    /// in front then, and the system says so a moment later, as after a click.
    private func waitForModifiersRelease() async throws {
        var commandWasHeld = false
        for _ in 0..<Self.releasePollLimit {
            let held = system.heldModifiers().intersection(Self.watchedModifiers)
            if held.isEmpty {
                guard commandWasHeld else { return }
                commandWasHeld = false
                try await Task.sleep(for: .seconds(Self.clickIsReported))
                continue
            }
            if held.contains(.maskCommand) { commandWasHeld = true }
            try await Task.sleep(for: Self.releasePollInterval)
        }
        throw TextInsertionError.modifiersStillHeld
    }

    public func waitOutAClick() async {
        try? await waitUntilClicksAreReported()
    }

    /// Ask who is in front only once the last click is surely told.
    private func waitUntilClicksAreReported() async throws {
        let limit = ContinuousClock.now + Self.clickingLimit
        while true {
            let since = system.secondsSinceAClick()
            if since >= Self.clickIsHeard { return }
            if since >= Self.clickIsReported { break }
            guard ContinuousClock.now < limit else { throw TextInsertionError.targetChanged }
            try await Task.sleep(for: .seconds(Self.clickIsReported - max(since, 0)))
        }
        let turn = MainThreadTurn()
        var came = turn.cameAt
        while came == nil {
            guard ContinuousClock.now < limit else { throw TextInsertionError.targetChanged }
            try await Task.sleep(for: Self.readPollInterval)
            came = turn.cameAt
        }
        // It was busy, and what it missed comes together with our turn.
        if let came, came - turn.askedAt > Self.readPollInterval { try await Task.sleep(for: Self.readQuiet) }
    }
}

/// One turn of our main thread's loop where a paste is served: the common
/// modes, panels and menus included. Not the main actor, whose queue waits
/// while a panel runs inside one of its jobs.
private final class MainThreadTurn: @unchecked Sendable {
    let askedAt = ContinuousClock.now
    private let lock = NSLock()
    private var came: ContinuousClock.Instant?

    init() {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { [self] in
            lock.withLock { came = .now }
        }
        CFRunLoopWakeUp(main)
    }

    /// When the main thread took it, if it has.
    var cameAt: ContinuousClock.Instant? {
        lock.withLock { came }
    }
}
