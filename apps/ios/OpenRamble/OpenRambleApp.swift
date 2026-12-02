import CoreSpotlight
import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

@main
struct OpenRambleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app.setup)
                .environment(app.diarization)
                .environment(app.dictation)
                .environment(app.dictation.store)
                .environment(app.words)
                // Words are shown as they are spoken only while someone can read them.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    app.dictation.hasReader = phase == .active
                    if phase == .active {
                        Task { await app.dictation.importPendingSharedFiles() }
                    }
                }
                // An audio or video file opened from Files, another app, or the Share Extension.
                .onOpenURL { url in
                    if url.isFileURL {
                        Task { await app.dictation.open(file: url) }
                    } else if url.scheme?.lowercased() == SharedImports.importURLScheme {
                        if url.host?.lowercased() == "keyboard-dictate" {
                            Task {
                                if await app.waitUntilReady() {
                                    await app.dictation.startForKeyboard()
                                }
                            }
                        } else {
                            Task { await app.dictation.importPendingSharedFiles() }
                        }
                    }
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

    private init() {
        diarization = DiarizationSetup.standard()
        diarization.start()
        setup = ModelSetup.standard(companion: diarization)
        dictation = Dictation(store: TakeStore.standard(), writer: Writer(), recorder: Self.recorder())
        words = WordBook.standard()
        dictation.learn(words.entries, snippets: words.snippets)
        words.onChange = { [dictation] in dictation.learn($0, snippets: $1) }
        // Not tied to a view: an intent can launch the app with no window.
        setup.start { [dictation] phase in
            await Self.follow(phase, dictation: dictation)
        }
        #if DEBUG
        setup.importFromLaunchArguments()
        #endif
        IntentBridge.install()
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
    private static func follow(_ phase: ModelSetup.Phase, dictation: Dictation) async {
        switch phase {
        case let .ready(directory):
            await dictation.modelBecameReady(at: directory)
        case .absent, .removing:
            if dictation.isModelOpen { await dictation.modelWasRemoved() }
        default:
            break
        }
    }
}

/// Receives what UIKit hands the app outside SwiftUI; the model download's
/// background events are handled beside the download, in ModelDownload.swift.
final class AppDelegate: NSObject, UIApplicationDelegate {}
