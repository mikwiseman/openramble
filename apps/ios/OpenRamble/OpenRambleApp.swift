import CoreSpotlight
import DictationCore
import LocalASR
import OpenRambleKit
import SwiftUI
import UIKit

@main
struct OpenRambleApp: App {
    @AppStorage(RambleAppearance.key) private var appearance: RambleAppearance = .system
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @State private var isSceneCaptured = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environment(app.setup)
                    .environment(app.diarization)
                    .environment(app.dictation)
                    .environment(app.dictation.store)
                    .environment(app.words)
                if scenePhase != .active || isSceneCaptured {
                    Bauspiel.Palette.page
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                }
            }
            .preferredColorScheme(appearance.scheme)
            .onChange(of: appearance) { _, _ in app.dictation.syncKeyboardSnapshot() }
            .background {
                SceneCaptureObserver { captured in
                    isSceneCaptured = captured
                }
            }
            // Words are shown as they are spoken only while someone can read them.
            .onChange(of: scenePhase, initial: true) { _, phase in
                    let active = phase == .active
                    app.dictation.hasReader = active
                    app.dictation.handleApplicationState(active: active)
                    if active {
                        Task {
                            await app.dictation.importPendingSharedFiles()
                            await app.dictation.importKeyboardTakes()
                        }
                    }
                }
                // An audio, video, or dictionary file opened from Files, AirDrop,
                // another app, QR camera link, or the Share Extension.
                .onOpenURL { url in
                    if DictionarySyncLink.isDictionaryURL(url) {
                        app.importDictionaryURL(url)
                    } else if url.isFileURL {
                        if url.pathExtension.lowercased() == ContinuityBundle.fileExtension {
                            app.importContinuityPack(url)
                            return
                        }
                        if url.pathExtension.lowercased() == "json", app.importDictionaryFileIfValid(url) {
                            return
                        }
                        Task { await app.dictation.open(file: url) }
                    } else if url.scheme?.lowercased() == SharedImports.importURLScheme {
                        if url.host?.lowercased() == "keyboard-dictate" {
                            Task {
                                if await app.waitUntilReady() {
                                    await app.dictation.startForKeyboard(field: KeyboardBridge.requestedField(for: url))
                                }
                            }
                        } else {
                            Task { await app.dictation.importPendingSharedFiles() }
                        }
                    }
                }
                .onContinueUserActivity(DictionarySyncLink.handoffActivityType) { activity in
                    guard let payload = activity.userInfo?["bundle"] as? Data else { return }
                    app.importHandoffDictionary(payload)
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                          case let .take(id) = SpotlightIndexer.parseIdentifier(identifier) else { return }
                    app.dictation.pendingSpotlightTakeID = id
                }
        }
    }
}

/// The objects the whole app shares, the App Intents included.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let setup: ModelSetup
    let diarization: DiarizationSetup
    let dictation: Dictation
    let words: WordBook
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    private init() {
        // DictationCore's own words (Apple Intelligence presets and errors, the
        // dictionary's errors) follow the language this app is shown in.
        L10n.shared.followTheMacUntilChosen(preferredLanguages: Bundle.main.preferredLocalizations)
        let active = UIApplication.shared.applicationState == .active
        let transcriber = LocalTranscriber(engine: OreAdapter(gpuEnabled: active))
        let diarization = DiarizationSetup.standard()
        self.diarization = diarization
        diarization.start()
        setup = ModelSetup.standard(companion: diarization)
        let voiceLockBackend = Dictation.VoiceLockBackend(
            isModelReady: { [diarization] in diarization.isReady },
            warmModel: { [diarization] in diarization.warmVoiceLockModel() },
            voiceEmbedding: { [diarization] samples in await diarization.voiceEmbedding(samples: samples) },
            voiceSimilarity: { [diarization] samples, voiceprint in
                await diarization.voiceSimilarity(samples: samples, against: voiceprint)
            },
            voiceScan: { [diarization] samples, voiceprint in
                await diarization.voiceScan(samples: samples, against: voiceprint)
            },
            voiceFDDT: { [diarization] samples, voiceprint in
                await diarization.voiceFDDT(samples: samples, against: voiceprint)
            }
        )
        Dictation.removeLeftSound()
        dictation = Dictation(
            store: TakeStore.standard(),
            writer: Writer(transcriber: transcriber),
            recorder: Self.recorder(),
            voiceLockBackend: voiceLockBackend
        )
        Task { await LiveActivityController.endLeftBehind() }
        if dictation.voiceLockEnabled, diarization.isReady {
            diarization.warmVoiceLockModel()
        }
        words = WordBook.standard()
        dictation.learn(words.entries, snippets: words.snippets)
        words.onChange = { [dictation] in dictation.learn($0, snippets: $1) }
        installLifecycleObservers()
        refreshComputePolicy()
        // Not tied to a view: an intent can launch the app with no window.
        setup.start { [dictation] phase in
            try await Self.follow(phase, dictation: dictation)
        }
        #if DEBUG
        setup.importFromLaunchArguments()
        #endif
        IntentBridge.install()
        WatchIntakeReceiver.shared.start { [dictation] url, metadata in
            _ = await dictation.importWatchClip(at: url, metadata: metadata)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dictation.handleApplicationState(active: true)
                    self?.refreshComputePolicy()
                    // Right after launch the system may not list them all yet.
                    Task { await LiveActivityController.endLeftBehind() }
                }
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dictation.handleApplicationState(active: false)
                }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dictation.handleBackgrounded()
                }
            },
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dictation.handleMemoryWarning()
                }
            },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshComputePolicy()
                }
            },
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshComputePolicy()
                }
            },
        ]
    }

    private func refreshComputePolicy() {
        let info = ProcessInfo.processInfo
        dictation.applyComputePolicy(
            lowPowerMode: info.isLowPowerModeEnabled,
            thermalState: info.thermalState
        )
    }

    /// Imports a compact `openramble://dictionary?...` sync link (e.g. scanned via QR).
    func importDictionaryURL(_ url: URL) {
        do {
            let bundle = try DictionarySyncLink.decode(url)
            let result = words.merge(bundle: bundle)
            dictation.showMessage(WordsView.summary(added: result.added, updated: result.updated))
        } catch {
            dictation.showMessage(error.localizedDescription)
        }
    }

    /// Imports an AirDropped or Files `.json` file if it is a valid OpenRamble dictionary.
    @discardableResult
    func importDictionaryFileIfValid(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? LocalFile.read(url),
              let bundle = try? DictionaryTransfer.readBundle(data) else {
            return false
        }
        let result = words.merge(bundle: bundle)
        dictation.showMessage(WordsView.summary(added: result.added, updated: result.updated))
        return true
    }

    /// Imports a zero-cloud `.ramblepack` Continuity Pack from Files or AirDrop.
    func importContinuityPack(_ url: URL) {
        do {
            let report = try ContinuityPackService.importPack(
                from: url,
                into: dictation.store,
                words: words,
                onVoiceLockProfile: { [dictation] profile in
                    dictation.importVoiceLockProfile(profile)
                }
            )
            dictation.showMessage(report.summary)
        } catch {
            dictation.showMessage(error.localizedDescription)
        }
    }

    /// Receives a dictionary + snippets bundle over Apple Continuity Handoff (zero cloud).
    func importHandoffDictionary(_ payload: Data) {
        do {
            let bundle = try DictionarySyncLink.decodeHandoffPayload(payload)
            let result = words.merge(bundle: bundle)
            dictation.showMessage(WordsView.summary(added: result.added, updated: result.updated))
        } catch {
            dictation.showMessage(error.localizedDescription)
        }
    }

    /// Waits a few seconds for the model to open, for an intent that arrived
    /// as the app launched. False if there is no model to open.
    func waitUntilReady() async -> Bool {
        for _ in 0..<200 {
            if dictation.isModelOpen { return true }
            switch setup.phase {
            case .absent, .failed, .downloading, .removing: return false
            default: try? await Task.sleep(for: .milliseconds(50))
            }
        }
        return dictation.isModelOpen
    }

    private static func recorder() -> any VoiceRecording {
        #if DEBUG
        if let replay = ReplayRecorder.fromLaunchArguments() { return replay }
        #endif
        return MicrophoneRecorder()
    }

    /// The model is opened whenever it becomes ready and closed when removed.
    static func follow(_ phase: ModelSetup.Phase, dictation: Dictation) async throws {
        switch phase {
        case let .ready(directory):
            guard await dictation.modelBecameReady(at: directory) else { throw Writer.Failure.notReady }
        case .absent, .removing:
            if dictation.isModelOpen { await dictation.modelWasRemoved() }
        default:
            break
        }
    }
}

/// Receives what UIKit hands the app outside SwiftUI; the model download's
/// background events are handled beside the download, in ModelDownload.swift.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Closed from the app switcher while it recorded: the recording is on
    /// disk and is written at the next launch, but the card must go now.
    func applicationWillTerminate(_ application: UIApplication) {
        LiveActivityController.endAllBeforeClosing()
    }
}

/// Observes `UITraitSceneCaptureState` without deprecated `UIScreen.main` APIs
/// so screen recording and AirPlay mirroring cover dictated text automatically.
private struct SceneCaptureObserver: UIViewRepresentable {
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.onChange = onChange
        uiView.reportCurrent()
    }

    final class ObserverView: UIView {
        var onChange: ((Bool) -> Void)?
        private var lastReported: Bool?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isHidden = true
            registerForTraitChanges([UITraitSceneCaptureState.self]) { (self: ObserverView, _) in
                self.reportCurrent()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportCurrent()
        }

        func reportCurrent() {
            let captured = traitCollection.sceneCaptureState == .active
            guard captured != lastReported else { return }
            lastReported = captured
            onChange?(captured)
        }
    }
}
