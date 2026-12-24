import DictationCore
import Foundation
import LocalASR
import OpenRambleKit
import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Inline Voice-Note Reader Share Extension:
/// Receives WhatsApp, Telegram, Signal, Voice Memos, and Files audio/video
/// messages (Ogg/Opus, M4A, WAV, MP3, MP4), transcribes them right inline inside
/// the Share Sheet using the local speech engine on 2 CPU threads, and offers
/// 1-tap `.localOnly` Copy and 1-tap Save to Library. Falls back smoothly to
/// opening the main app when multiple files arrive or extension memory is tight.
@MainActor
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let status = ShareStatus()
    private let writer: Writer
    private let cleanup: ShareSessionCleanup
    private var started = false

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let writer = Writer(transcriber: LocalTranscriber(engine: OreAdapter(gpuEnabled: false)))
        self.writer = writer
        self.cleanup = ShareSessionCleanup(onReleaseResources: {
            Task { await writer.unload() }
        })
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) {
        let writer = Writer(transcriber: LocalTranscriber(engine: OreAdapter(gpuEnabled: false)))
        self.writer = writer
        self.cleanup = ShareSessionCleanup(onReleaseResources: {
            Task { await writer.unload() }
        })
        super.init(coder: coder)
    }

    deinit {
        cleanup.cleanupOnDismiss()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Bauspiel.UIPalette.sheet

        let host = UIHostingController(rootView: ShareStatusView(
            status: status,
            onCopy: { [weak self] in self?.copyTranscript() },
            onSaveToLibrary: { [weak self] in self?.saveToLibrary() },
            onOpenApp: { [weak self] in self?.openContainingApp() },
            onDone: { [weak self] in self?.dismissExtension() }
        ))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let task = Task { await handleSharedItems() }
        cleanup.setActiveTask(task)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cleanup.cleanupOnDismiss()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        Task { [writer] in await writer.trimMemory() }
    }

    private func handleSharedItems() async {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }

        var staged: [URL] = []
        var lastError: Error?

        for provider in providers {
            guard !Task.isCancelled, !cleanup.isDismissed else { return }
            do {
                if let url = try await stageAttachment(from: provider) {
                    if cleanup.registerStagedURL(url) {
                        staged.append(url)
                    } else {
                        return
                    }
                }
            } catch {
                lastError = error
            }
        }

        guard !Task.isCancelled, !cleanup.isDismissed else { return }

        guard !staged.isEmpty else {
            showFailure(lastError.map(Self.describe) ?? String(localized: "No audio or video file found."))
            return
        }

        let models = Self.availableModels()
        let route = ShareTranscriptionPolicy.route(
            modelReady: !models.isEmpty,
            headroomBytes: Int(os_proc_available_memory())
        )

        // Single voice note + ready local model + healthy headroom -> transcribe right inline!
        if staged.count == 1,
           case let .transcribeInline(maxSegmentSeconds) = route,
           ShareTranscriptionPolicy.isSupportedAudioExtension(staged[0].pathExtension) {
            await transcribeInline(url: staged[0], models: models, maxSegmentSeconds: maxSegmentSeconds)
            return
        }

        cleanup.markSavedToLibrary()
        openContainingApp()
    }

    private func transcribeInline(url: URL, models: [URL], maxSegmentSeconds: Int) async {
        status.phase = .transcribing(progress: 0)
        do {
            try await writer.prepareFirstAvailable(models)
            try Task.checkCancellation()
            await writer.setActiveCPUThreads(2)
            let polish = Self.loadPolish()
            await writer.know(polish.vocabulary)

            let words = try await writer.write(
                fileURL: url,
                polish: polish,
                maxSegmentSeconds: maxSegmentSeconds,
                onProgress: { [weak self] update in
                    Task { @MainActor [weak self] in
                        self?.status.phase = .transcribing(progress: update.fraction)
                    }
                }
            )
            await writer.unload()
            guard !Task.isCancelled, !cleanup.isDismissed else { return }
            let clean = words.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                status.phase = .transcript(text: String(localized: "No words were heard in this recording."), isEmptySpeech: true)
            } else {
                status.phase = .transcript(text: clean, isEmptySpeech: false)
            }
        } catch is CancellationError {
            await writer.unload()
        } catch ASREngineError.cancelled {
            await writer.unload()
        } catch {
            await writer.unload()
            guard !Task.isCancelled, !cleanup.isDismissed else { return }
            // Never lose a shared voice note: if inline decode fails (e.g. tight memory
            // or container format), hand it straight to the main app.
            cleanup.markSavedToLibrary()
            openContainingApp()
        }
    }

    private func copyTranscript() {
        guard case let .transcript(text, isEmptySpeech) = status.phase, !isEmptySpeech else { return }
        Clipboard.copy(text)
        status.copied = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.status.copied = false
        }
    }

    private func saveToLibrary() {
        cleanup.markSavedToLibrary()
        status.saved = true
    }

    private func dismissExtension() {
        cleanup.cleanupOnDismiss()
        finish()
    }

    private func stageAttachment(from provider: NSItemProvider) async throws -> URL? {
        if let match = Self.preferredMediaType(for: provider) {
            return try await stageFileRepresentation(provider: provider, typeIdentifier: match.identifier, suggestedExtension: match.ext)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return try await stageFileURL(provider: provider)
        }
        return nil
    }

    private func stageFileRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        suggestedExtension: String?
    ) async throws -> URL? {
        let nameExtension = provider.suggestedName.flatMap { URL(fileURLWithPath: $0).pathExtension }
        let preferredExt = (nameExtension?.isEmpty == false) ? nameExtension : suggestedExtension
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                do {
                    let staged = try SharedImports.stage(from: url, suggestedExtension: preferredExt)
                    continuation.resume(returning: staged)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stageFileURL(provider: NSItemProvider) async throws -> URL? {
        let nameExtension = provider.suggestedName.flatMap { URL(fileURLWithPath: $0).pathExtension }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let fileURL: URL?
                if let url = item as? URL {
                    fileURL = url
                } else if let data = item as? Data {
                    fileURL = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    fileURL = nil
                }
                guard let fileURL, fileURL.isFileURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let scoped = fileURL.startAccessingSecurityScopedResource()
                defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
                do {
                    let staged = try SharedImports.stage(from: fileURL, suggestedExtension: nameExtension)
                    continuation.resume(returning: staged)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func openContainingApp() {
        cleanup.markSavedToLibrary()
        cleanup.cleanupOnDismiss()
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(SharedImports.importURL, options: [:]) { [weak self] _ in
                    self?.finish()
                }
                return
            }
            responder = current.next
        }
        finish()
    }

    private func showFailure(_ message: String) {
        status.phase = .failed(message)
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private static func availableModels() -> [URL] {
        guard let current = try? ModelManifest.bundled(),
              let root = SharedModel.root() else { return [] }
        let previous = (try? ModelManifest.bundledPreviousList()) ?? []
        return ([current] + previous).compactMap {
            ModelInstallLayout.readyEngineDirectory(manifests: [$0], root: root)
        }
    }

    private static func loadPolish() -> Polish {
        guard let file = KeyboardBridge.loadWords(),
              let book = try? DictionaryTransfer.readBundle(file) else {
            return Polish()
        }
        return Polish(replacements: book.replacements, snippets: book.snippets)
    }

    private static func preferredMediaType(for provider: NSItemProvider) -> (identifier: String, ext: String?)? {
        var genericMatch: String?
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier),
                  type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
            else { continue }
            if let ext = type.preferredFilenameExtension, !ext.isEmpty {
                return (identifier, ext)
            }
            if genericMatch == nil {
                genericMatch = identifier
            }
        }
        if let genericMatch {
            return (genericMatch, nil)
        }
        for fallback in [UTType.audio, UTType.movie, UTType.audiovisualContent] {
            if provider.hasItemConformingToTypeIdentifier(fallback.identifier) {
                return (fallback.identifier, fallback.preferredFilenameExtension)
            }
        }
        return nil
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return String(localized: "There isn’t enough free space on this \(DeviceName.current).")
        }
        return String(localized: "Ramble could not open that file.")
    }
}

@MainActor
@Observable
private final class ShareStatus {
    enum Phase: Equatable {
        case opening
        case transcribing(progress: Double)
        case transcript(text: String, isEmptySpeech: Bool)
        case failed(String)
    }

    var phase: Phase = .opening
    var copied = false
    var saved = false
}

private struct ShareStatusView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let status: ShareStatus
    let onCopy: () -> Void
    let onSaveToLibrary: () -> Void
    let onOpenApp: () -> Void
    let onDone: () -> Void

    private static func percent(_ progress: Double) -> String {
        progress.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    var body: some View {
        VStack(spacing: 16) {
            switch status.phase {
            case .opening:
                SignView(sign: .writing, size: 24)
                Text("Opening in Ramble")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)

            case let .transcribing(progress):
                SignView(sign: .writing, size: 24)
                Text(progress > 0 ? "Writing · \(Self.percent(progress))" : "Writing")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
                if progress > 0 {
                    ProgressView(value: min(1, max(0, progress)))
                        .tint(Bauspiel.Palette.ink)
                        .frame(maxWidth: 220)
                }
                Button(action: onOpenApp) {
                    Text("Open in Ramble")
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .frame(minHeight: Bauspiel.Size.target)
                        .contentShape(.rect)
                }

            case let .transcript(text, isEmptySpeech):
                HStack {
                    Text("Voice note")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: onDone) {
                        Text("Done")
                            .typeset(Bauspiel.Typography.labelCompact)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .frame(minWidth: Bauspiel.Size.target, minHeight: Bauspiel.Size.target, alignment: .trailing)
                            .contentShape(.rect)
                    }
                }

                ScrollView {
                    Text(text)
                        .typeset(Bauspiel.Typography.words)
                        .foregroundStyle(isEmptySpeech ? Bauspiel.Palette.secondary : Bauspiel.Palette.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 10) {
                    if !isEmptySpeech {
                        Button(action: onCopy) {
                            Text(status.copied ? "Copied" : "Copy")
                                .typeset(Bauspiel.Typography.label)
                                .foregroundStyle(Bauspiel.Palette.onInk)
                                .frame(maxWidth: .infinity, minHeight: Bauspiel.Size.control)
                                .background(Bauspiel.Palette.ink, in: Capsule())
                        }
                        .buttonStyle(CapturePress())
                    }

                    Button(action: onSaveToLibrary) {
                        Text(status.saved ? "Saved" : "Save to History")
                            .typeset(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .frame(maxWidth: .infinity, minHeight: Bauspiel.Size.control)
                            .background(Bauspiel.Palette.well, in: Capsule())
                    }
                    .buttonStyle(CapturePress())
                    .disabled(status.saved)
                }
                .padding(.bottom, 12)

            case let .failed(failure):
                SignView(sign: .needsYou, size: 32)
                Text(failure)
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onDone) {
                    Text("Done")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.onInk)
                        .padding(.horizontal, Bauspiel.Size.buttonPadding)
                        .frame(minWidth: Bauspiel.Size.buttonMinWidth, minHeight: Bauspiel.Size.control)
                        .background(Bauspiel.Palette.ink, in: Capsule())
                }
                .buttonStyle(CapturePress())
            }
        }
        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { NeutralSurface() }
        .onChange(of: status.phase) { _, phase in
            switch phase {
            case .opening, .transcribing: break
            case .transcript: AccessibilityNotification.ScreenChanged().post()
            case let .failed(failure): AccessibilityNotification.Announcement(failure).post()
            }
        }
        .onChange(of: status.copied) { _, copied in
            if copied { AccessibilityNotification.Announcement(String(localized: "Copied")).post() }
        }
        .onChange(of: status.saved) { _, saved in
            if saved { AccessibilityNotification.Announcement(String(localized: "Saved")).post() }
        }
    }
}
