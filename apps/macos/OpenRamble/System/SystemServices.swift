import AVFoundation
import AppKit
import DictationCore
import Darwin
import Foundation
import LocalASR

// MARK: - Active application snapshot

/// A lock-only snapshot of the application that most recently became active.
///
/// The hotkey path must never synchronously ask WindowServer/LaunchServices for
/// the frontmost application after microphone capture has started. If that IPC
/// wedges, MainActor cannot receive key-up or Escape while the microphone keeps
/// recording. NSWorkspace already publishes the exact application in its
/// activation notification, so production keeps that answer ahead of time and
/// key-down reads that cache and schedules the field lookup off-thread.
///
/// That notification comes a moment after the application. Whoever changes to
/// another window and presses the key in the same moment would dictate into the
/// one they left, so an activation reported right after a press corrects it.
final class ActiveApplicationSnapshot: @unchecked Sendable {
    /// Nobody presses the key and then goes to another application in less:
    /// what is reported so soon after a press was in front before it.
    static let reportedLate = Duration.milliseconds(250)

    /// What a press was told, and the correction. Guarded by `lock`.
    private final class Press: @unchecked Sendable {
        let at: ContinuousClock.Instant
        let place: TargetApplication
        var correction: TargetApplication?

        init(at: ContinuousClock.Instant, place: TargetApplication) {
            self.at = at
            self.place = place
        }
    }

    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var presses: [Press] = []
    private let center: NotificationCenter
    private var observer: (any NSObjectProtocol)?
    private var target: TargetApplication?
    private let visit: WritingVisit?

    /// Told by hand which application comes to the front, for tests.
    init(visit: WritingVisit?, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.visit = visit
        self.now = now
        center = NotificationCenter()
    }

    init(workspace: NSWorkspace = .shared, visit: WritingVisit? = nil) {
        self.visit = visit
        now = { .now }
        center = workspace.notificationCenter
        observer = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: workspace,
            queue: nil
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication
            else { return }
            self?.store(application, onlyIfEmpty: false)
        }

        // Seed the cache away from MainActor. A slow initial LaunchServices
        // lookup may delay only the first available destination snapshot; it
        // can never hold the UI or a live microphone. A later activation
        // notification wins over this best-effort seed.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let application = NSWorkspace.shared.frontmostApplication else { return }
            self?.store(application, onlyIfEmpty: true)
        }
    }

    deinit {
        if let observer { center.removeObserver(observer) }
    }

    func current() -> TargetApplication? {
        guard let app = lock.withLock({ target }) else { return nil }
        var place = visit?.placeOfThePerson(whileInFront: app) ?? app.guardingFocus()
        let press = Press(at: now(), place: place)
        lock.withLock {
            presses.removeAll { $0.at + Self.reportedLate <= press.at }
            presses.append(press)
        }
        place.reportedLate = { [lock] in lock.withLock { press.correction } }
        return place
    }

    /// Told by the system, a moment after it happened.
    func cameToTheFront(_ application: TargetApplication) {
        // Ramble brings a window forward to write in it. The person did not go
        // there, and neither did they when one of Ramble's own windows opens.
        let isThePersons = visit?.placeOfThePerson(whileInFront: application) == nil
            && application.processIdentifier != getpid()
        lock.withLock { target = application }
        visit?.cameToTheFront(application)
        guard isThePersons else { return }
        let time = now()
        lock.withLock {
            for press in presses where time < press.at + Self.reportedLate {
                press.correction = application.isSameApplication(as: press.place) ? nil : application.guardingFocus()
            }
        }
    }

    private func store(_ application: NSRunningApplication, onlyIfEmpty: Bool) {
        let snapshot = TargetApplication(
            bundleIdentifier: application.bundleIdentifier,
            processIdentifier: application.processIdentifier,
            localizedName: application.localizedName
        )
        if onlyIfEmpty {
            lock.withLock { target = target ?? snapshot }
        } else {
            cameToTheFront(snapshot)
        }
    }
}

// The opaque AX reference is immutable and used solely for equality. Never
// read a field's value, selection or title, and never query AX on key-down.
private struct FocusedElement: Equatable, @unchecked Sendable {
    let element: AXUIElement

    static func == (lhs: Self, rhs: Self) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

/// What an application said about where the caret is.
///
/// "No answer" and "no field" are different things. A busy application misses
/// the short deadline and says nothing: asking again a moment later works. An
/// application that draws its own fields answers at once that it has none, and
/// then its window is the best name there is for the place.
enum FocusReading<Element: Equatable & Sendable>: Equatable, Sendable {
    case noAnswer
    case place(field: Element?, window: Element?)

    /// Whether the words may still go where the person started speaking.
    ///
    /// A known field must be the same field. Without one, a known window must
    /// be the same window. An application that says neither is judged by its
    /// process alone, as before. One that named its place at the start and
    /// says nothing now is not trusted: the words wait instead.
    func stillHolds(_ now: Self) -> Bool {
        guard case .place(let field, let window) = self else { return true }
        guard case .place(let nowField, let nowWindow) = now else {
            return field == nil && window == nil
        }
        if let field { return nowField == field }
        guard let window else { return true }
        return nowWindow == window
    }
}

extension FocusReading where Element == FocusedElement {
    fileprivate static func read(in pid: pid_t) -> Self {
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.05) == .success else { return .noAnswer }
        var answered = true
        func ask(_ attribute: String) -> FocusedElement? {
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
            if result == .cannotComplete { answered = false }
            guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return FocusedElement(element: value as! AXUIElement)
        }
        let field = ask(kAXFocusedUIElementAttribute)
        let window = answered ? ask(kAXFocusedWindowAttribute) : nil
        return answered || field != nil ? .place(field: field, window: window) : .noAnswer
    }
}

extension FocusedElement {
    /// Out of the Dock and in front of the other windows of its application.
    ///
    /// A field is never asked to take the keyboard: one in a tab that is not
    /// shown says yes, and the words go where nobody sees them.
    fileprivate func bringForward() {
        AXUIElementSetMessagingTimeout(element, 0.2)
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
}

extension TargetApplication {
    /// Capture off the hotkey path, asking again while a busy application says
    /// nothing. The place must still match before each key.
    func guardingFocus<Element: Equatable & Sendable>(
        attempts: Int = 4,
        pause: Duration = .milliseconds(80),
        raise: (@Sendable (_ window: Element) -> Void)? = nil,
        _ read: @escaping @Sendable () -> FocusReading<Element>
    ) -> Self {
        @Sendable func ask() async -> FocusReading<Element> {
            var reading = read()
            for _ in 1..<max(1, attempts) where reading == .noAnswer {
                try? await Task.sleep(for: pause)
                reading = read()
            }
            return reading
        }
        var app = self
        let first = Task.detached(priority: .userInitiated) { await ask() }
        app.hasOriginalFocus = {
            let original = await first.value
            guard original != .noAnswer else { return true }
            let now = await Task.detached(priority: .userInitiated) { await ask() }.value
            return original.stillHolds(now)
        }
        if let raise {
            app.raiseWindow = {
                let original = await first.value
                guard case .place(_, let window?) = original else { return }
                await Task.detached(priority: .userInitiated) {
                    raise(window)
                    // An application answers for the change a moment later, and
                    // a window needs a while to come out of the Dock. Its field
                    // comes with it, or the words wait.
                    for _ in 0..<60 where !original.stillHolds(read()) {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }.value
            }
        }
        return app
    }

    /// The same for the field that has the keyboard in this application now.
    fileprivate func guardingFocus(attempts: Int = 4) -> Self {
        let pid = processIdentifier
        return guardingFocus(attempts: attempts, raise: { $0.bringForward() }) { FocusReading.read(in: pid) }
    }

    /// The same, and it has been read: what happens next may move the keyboard.
    func guardingFocusNow() async -> Self {
        let place = guardingFocus(attempts: 1)
        _ = await place.hasOriginalFocus?()
        return place
    }
}

// MARK: - Permissions

/// Permissions, without which dictation does not work.
@MainActor
public enum Permissions {
    /// The four states macOS reports for a protected media device. Keeping
    /// `notDetermined` separate from `denied` lets the recorder ask once at
    /// the right moment instead of sending people straight to Settings.
    public enum CaptureState: Sendable, Equatable {
        case notDetermined
        case granted
        case denied
        case restricted

        public var isGranted: Bool { self == .granted }
        public var needsSettings: Bool { self == .denied || self == .restricted }
    }

    public enum Status: Sendable, Equatable {
        case granted
        case denied
    }

    /// Universal access: needed for both hotkeys and text insertion.
    ///
    /// A separate “Input Monitoring” permission is not required - System Monitor
    /// events work under the same access.
    public nonisolated static var accessibility: Status {
        AXIsProcessTrusted() ? .granted : .denied
    }

    /// Request access by showing the system window.
    @discardableResult
    public static func requestAccessibility() -> Bool {
        // Take the key as a string: the system constant is declared mutable
        // variable and fails Swift 6 thread safety check.
        let options = ["AXTrustedCheckOptionPrompt": true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    public nonisolated static var microphone: Status {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .granted : .denied
    }

    public nonisolated static var microphoneCaptureState: CaptureState {
        captureState(for: .audio)
    }

    public static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    public static func openMicrophoneSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        NSWorkspace.shared.open(url)
    }

    /// Where the Mac's own control of the microphone is.
    public static func openSoundInputSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!
        NSWorkspace.shared.open(url)
    }

    /// The pane macOS calls Screen & System Audio Recording, where the tap's
    /// permission lives.
    public static func openSystemAudioSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        NSWorkspace.shared.open(url)
    }

    public static func requestCamera() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    public nonisolated static var cameraCaptureState: CaptureState {
        captureState(for: .video)
    }

    public static func openCameraSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
        NSWorkspace.shared.open(url)
    }

    /// Where macOS asks whether an app may look for other devices nearby.
    public static func openLocalNetworkSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
        NSWorkspace.shared.open(url)
    }

    /// Keyboard, where input sources are added.
    public static func openKeyboardSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        NSWorkspace.shared.open(url)
    }

    public static func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    private nonisolated static func captureState(for mediaType: AVMediaType) -> CaptureState {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .notDetermined: return .notDetermined
        case .authorized: return .granted
        case .restricted: return .restricted
        case .denied: return .denied
        @unknown default: return .denied
        }
    }
}

/// Read permissions.
///
/// Behind the protocol - because the real answers depend on what the person
/// once allowed (in the test - to the test runner), and not from the logic being tested.
@MainActor
/// Sendable on purpose: the permission poll reads these off the main thread.
/// Both underlying APIs (`AXIsProcessTrusted`, `authorizationStatus`) are
/// thread-safe synchronous IPC — exactly the kind of call that must not sit
/// on the main thread once a second, where a slow daemon under system load
/// turns into a frozen interface.
public protocol PermissionReading: Sendable {
    nonisolated var accessibilityGranted: Bool { get }
    nonisolated var microphoneGranted: Bool { get }
    /// macOS already has a "no" for the microphone, from the person or from a
    /// rule on this Mac. It will not ask again, so setup must not promise a
    /// question: only System Settings can turn the microphone on.
    nonisolated var microphoneRefused: Bool { get }
}

public struct SystemPermissions: PermissionReading {
    public init() {}
    public nonisolated var accessibilityGranted: Bool { Permissions.accessibility == .granted }
    public nonisolated var microphoneGranted: Bool { Permissions.microphone == .granted }
    public nonisolated var microphoneRefused: Bool { Permissions.microphoneCaptureState.needsSettings }
}

/// The state of the live process, and not the position of the switch in Settings.
///
/// macOS may show an old TCC record enabled that does not match
/// designated requirement of the current binary. `AXIsProcessTrusted()` then
/// remains false, and this is the only authoritative answer for a running app.
public enum AccessibilityPermissionState: Sendable, Equatable {
    case denied
    case waitingForSettings
    case repairing
    case failed(String)
    case granted
}

@MainActor
public protocol AccessibilityManaging {
    @discardableResult
    func requestAccess() -> Bool
    func openSettings()
    func revealApplication()
    func resetAccess() async throws
    func relaunchApplication() async throws
}

public enum AccessibilityRecoveryError: LocalizedError, Equatable {
    case missingBundleIdentifier
    case resetFailed(Int32, String)

    public var errorDescription: String? {
        switch self {
        case .missingBundleIdentifier:
            return L10n.tr("The app has no bundle identifier.")
        case let .resetFailed(status, output):
            let suffix = output.isEmpty ? "" : " \(output)"
            return L10n.tr("tccutil exited with code %@.%@", String(describing: status), String(describing: suffix))
        }
    }
}

/// Supported recovery path: official AX API, System Settings,
/// `tccutil` on an explicit user command and a full relaunch of the process.
/// The application does not read or modify TCC.db directly.
@MainActor
public struct SystemAccessibilityManager: AccessibilityManaging {
    public init() {}

    public func requestAccess() -> Bool {
        Permissions.requestAccessibility()
    }

    public func openSettings() {
        Permissions.openAccessibilitySettings()
    }

    public func revealApplication() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public func resetAccess() async throws {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            throw AccessibilityRecoveryError.missingBundleIdentifier
        }

        // Waiting for completion - via terminationHandler, not waitUntilExit:
        // synchronous waiting on the main actor would freeze the interface for everything
        // running time tccutil.
        let result: (status: Int32, message: String) = try await withCheckedThrowingContinuation {
            continuation in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleIdentifier]
            process.standardOutput = output
            process.standardError = output
            process.terminationHandler = { finished in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let message = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: (finished.terminationStatus, message))
            }
            do {
                try process.run()
            } catch {
                // The process did not start - terminationHandler will not work.
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }

        guard result.status == 0 else {
            throw AccessibilityRecoveryError.resetFailed(result.status, result.message)
        }
    }

    public func relaunchApplication() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: configuration
        )
        // Quit can wait for a take to be saved. Called from here, on the main
        // queue, it would hold the very queue that the saving needs.
        RunLoop.main.perform {
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
    }
}

// MARK: - Sounds

private final class SoundSessionFence: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: DictationSessionID?
    private var activeSound: NSSound?

    func advance(to session: DictationSessionID) {
        let toStop: NSSound? = lock.withLock {
            if latest.map({ session >= $0 }) ?? true { latest = session }
            defer { activeSound = nil }
            return activeSound
        }
        // Stop any lingering attention chime before the next take opens a
        // Bluetooth headset: holding A2DP output open competes with HFP bringup.
        if let toStop {
            Task { @MainActor in toStop.stop() }
        }
    }

    func track(_ sound: NSSound?) {
        let previous: NSSound? = lock.withLock {
            defer { activeSound = sound }
            return activeSound
        }
        if let previous, previous !== sound {
            Task { @MainActor in previous.stop() }
        }
    }

    func accepts(_ session: DictationSessionID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return latest == session
    }
}

/// The single "look at the panel" signal.
///
/// The type is entirely tied to the main thread by design. Protocol Methods
/// `Sounding` are asynchronous and do not inherit the caller's executor: without this
/// marks the body would be executed on a common pool, and access to the state of the main
/// the stream from there drops the application at the first key press.
@MainActor
public struct SystemSounds: Sounding {
    private let enabled: @MainActor () -> Bool
    private let sessionFence = SoundSessionFence()

    public init(enabled: @escaping @MainActor () -> Bool = { true }) {
        self.enabled = enabled
    }

    public func playAttention() async {
        guard enabled() else { return }
        // Submarine: low and calm. What happened is recoverable — the text is
        // still offered in the menu — so the sound must not read as an alarm.
        let sound = NSSound(named: "Submarine")
        sessionFence.track(sound)
        sound?.play()
    }

    nonisolated public func advance(to session: DictationSessionID) {
        sessionFence.advance(to: session)
    }

    public func playAttention(session: DictationSessionID) async {
        guard sessionFence.accepts(session) else { return }
        await playAttention()
    }
}

// MARK: - Application paths

/// Where the application stores its files.
///
/// The root is set externally: the test must run in a temporary folder, not in
/// present Application Support of the person who is dictating at this moment.
public struct AppPaths: Sendable {
    private let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The usual location is Application Support for the current user.
    ///
    /// The directory itself is not created here: it will be created by the first `support()` together
    /// with your own folder. File system failure should be visible where we
    /// going to write, not when calculating the place name.
    public static func standard() -> AppPaths {
        #if DEBUG
        // Live verification must be able to point a debug build at a scratch
        // root. A HOME override does NOT do it: this FileManager API resolves
        // the real user record and ignores the environment, and a dev
        // instance sharing Takes/ with the production app once swallowed a
        // live recording. Debug builds only; release has no such path.
        if let override = ProcessInfo.processInfo.environment["OPENRAMBLE_SUPPORT_ROOT"],
           !override.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        #endif
        // For Application Support in the user's domain, the list is always exactly
        // one element. There is no backup route for this case intentionally:
        // inserting something else here would mean writing data in the wrong place.
        guard let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            preconditionFailure("The system did not report the Application Support location")
        }
        return AppPaths(root: Self.root(in: base, ownFolder: ownFolder))
    }

    /// A copy made by `scripts/private-copy.py` stands beside the installed Ramble
    /// and names a folder of its own in its Info.plist. No published build has the key.
    static let ownFolder = Bundle.main.object(forInfoDictionaryKey: "RambleOwnFolder") as? String

    static func root(in base: URL, ownFolder: String?) -> URL {
        guard let ownFolder, !ownFolder.isEmpty else { return base }
        precondition(!ownFolder.contains("/") && !ownFolder.hasPrefix("."), "Not the name of a folder: \(ownFolder)")
        return base.appending(path: ownFolder, directoryHint: .isDirectory)
    }

    /// Separate from recordings and from the opt-in performance research build.
    var diagnosticEvents: URL {
        root.appending(path: "OpenRamble/SupportLogs", directoryHint: .isDirectory)
    }

    /// Application data root.
    public func support() throws -> URL {
        let directory = root.appending(path: "OpenRamble", directoryHint: .isDirectory)
        let fileManager = FileManager.default

        // Builds released before the product rename used a different folder name.
        // Move the complete directory once so downloaded models and recovered audio
        // remain available after the update. The split spelling keeps the retired
        // brand out of current product metadata while documenting the migration.
        if !fileManager.fileExists(atPath: directory.path) {
            let legacyName = ["Wai", "Dictation"].joined()
            let legacy = root.appending(path: legacyName, directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: legacy.path) {
                try fileManager.moveItem(at: legacy, to: directory)
            }
        }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.returnToBackup(directory)
        return directory
    }

    /// Versions 0.64 and 0.65 marked this whole folder as not for backups, and
    /// so Time Machine left History and the recordings out.
    private static func returnToBackup(_ directory: URL) {
        var folder = directory
        guard (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try? folder.setResourceValues(values)
    }

    /// Views can check installed models without creating, migrating or changing backup flags.
    func installedModel(at relativePath: String) -> String? {
        let path = root.appending(path: "OpenRamble/Models", directoryHint: .isDirectory)
            .appending(path: relativePath, directoryHint: .notDirectory).path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    public func models() throws -> URL {
        try support().appending(path: "Models", directoryHint: .isDirectory)
    }

    /// Numeric sums kept for personal lip adaptation (`ORMSUM01`).
    /// The directory itself is created lazily only when the first lesson saves;
    /// when it already exists, owner-only permissions (`0700`/`0600`) and backup
    /// exclusion are enforced on it and its files.
    public func lipSums() throws -> URL {
        let dir = try support().appending(path: "LipSums", directoryHint: .isDirectory)
        LocalFile.hardenPrivateDirectoryContents(at: dir)
        return dir
    }

    /// Where notes are written during dictation.
    ///
    /// The file lives exactly until the end of recognition and is immediately deleted - voice
    /// The user should not remain on the disk.
    public func takes() throws -> URL {
        let directory = try support().appending(path: "Takes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.excludeFromBackup(directory)
        return directory
    }

    /// WAVs saved only after a technical error or process kill.
    public func audioRecovery() throws -> URL {
        let directory = try support().appending(path: "RecoveredAudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.excludeFromBackup(directory)
        return directory
    }

    /// Recordings the person made on purpose, kept until they delete them.
    ///
    /// Deliberately *not* excluded from backup, unlike the folders above.
    /// Those hold transient voice — a take exists for the seconds between
    /// speaking and inserting — and backing them up is pure downside. A
    /// recording is a document, the only copy of an hour of someone's day,
    /// and a disk failure silently destroying it is the worse outcome. The
    /// dictation history beside it is not excluded either.
    public func recordings() throws -> URL {
        let directory = try support().appending(path: "Recordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The lock held while someone dictates. Under the standard root it is
    /// the file the command-line tool probes to step aside; under a test
    /// root it is the test's own, never the installed app's.
    public func dictationPriorityLock() throws -> URL {
        _ = try support()
        return DictationPriority.location(under: root)
    }

    /// The volume that was found while the sound is turned down for a
    /// dictation. A test root has its own, like the lock.
    func volumeNote() throws -> URL {
        try support().appending(path: "volume.json")
    }


    /// Recordings and recovered texts are not something worth storing in backup
    /// copies: this is the content of the user's speech.
    ///
    /// The error is not swallowed. The dictation that silently went into backup is exactly what
    /// what a person does not expect from a private product, and he would like to know about it
    /// out of nowhere.
    static func excludeFromBackup(_ url: URL) throws {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try target.setResourceValues(values)
    }
}

extension Notification.Name {
    /// What this Ramble and the command line tell each other (`LocalNotice`). The command
    /// line belongs to the installed one, so a private copy beside it says the words with
    /// its own name and hears no others.
    static func said(_ notice: String, by ownFolder: String? = AppPaths.ownFolder) -> Notification.Name {
        Notification.Name(ownFolder.map { "\(notice).\($0)" } ?? notice)
    }
}

// MARK: - Retired MCP staging cleanup

/// Removes voice files left by the retired 0.6.x MCP helper after an app or
/// agent crash. The old helper staged only `audio-<UUID>.<short-extension>`
/// inside the app's private Darwin temporary namespace. Keeping this small,
/// exact parser in the upgrade path avoids retaining those recordings forever
/// without bringing the public MCP server back into the product.
enum LegacyAgentStagingCleanup {
    private static let productionNamespace = "is.waiwai.dictation"
    private static let developmentNamespace = "is.waiwai.dictation.dev"

    static func removeAbandonedAudio(
        bundleIdentifier: String,
        temporaryDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        // A private copy had no agent, and what the installed Ramble's left isn't its own.
        guard [productionNamespace, developmentNamespace].contains(bundleIdentifier) else { return }
        guard let temporaryDirectory = temporaryDirectory ?? darwinUserTemporaryDirectory()
        else { return }

        let runtime = temporaryDirectory.appending(
            path: bundleIdentifier,
            directoryHint: .isDirectory
        )
        let incoming = runtime.appending(path: "incoming", directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: incoming.path) {
            for name in try fileManager.contentsOfDirectory(atPath: incoming.path)
            where isRetiredAudioName(name) {
                // `removeItem` removes a symlink itself rather than following it.
                // The exact basename parser also prevents escaping `incoming/`.
                try fileManager.removeItem(at: incoming.appending(path: name))
            }

            if (try? fileManager.contentsOfDirectory(atPath: incoming.path).isEmpty) == true {
                try? fileManager.removeItem(at: incoming)
            }
        }
        let retiredSocket = runtime.appending(path: "agent-v1.sock")
        if fileManager.fileExists(atPath: retiredSocket.path) {
            try? fileManager.removeItem(at: retiredSocket)
        }
        if (try? fileManager.contentsOfDirectory(atPath: runtime.path).isEmpty) == true {
            try? fileManager.removeItem(at: runtime)
        }
    }

    private static func darwinUserTemporaryDirectory() -> URL? {
        let requiredBytes = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard requiredBytes > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: requiredBytes)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, requiredBytes) > 0 else {
            return nil
        }
        return buffer.withUnsafeBufferPointer { pointer in
            guard let baseAddress = pointer.baseAddress else { return nil }
            return URL(fileURLWithPath: String(cString: baseAddress), isDirectory: true)
        }
    }

    private static func isRetiredAudioName(_ name: String) -> Bool {
        guard name.utf8.count <= 64, !name.contains("/"), !name.contains(":"),
              !name.utf8.contains(0)
        else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].hasPrefix("audio-"),
              UUID(uuidString: String(parts[0].dropFirst("audio-".count))) != nil,
              !parts[1].isEmpty,
              parts[1].utf8.count <= 10
        else { return false }
        return parts[1].unicodeScalars.allSatisfy {
            $0.isASCII && CharacterSet.alphanumerics.contains($0)
        }
    }
}
