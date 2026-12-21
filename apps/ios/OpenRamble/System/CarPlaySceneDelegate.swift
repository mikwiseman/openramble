import DictationCore
import Foundation
import UIKit
#if canImport(CarPlay)
@preconcurrency import CarPlay
#endif

/// Pure, unit-testable 2-block hands-free CarPlay controller:
/// Block 1: `New Ramble` (start fresh or stop active)
/// Block 2: `Continue Last Ramble` (45-min `RollingRamblePolicy` window)
@MainActor
final class CarPlayController {
    enum Action: String, Equatable, Sendable {
        case newRamble
        case continueLastRamble
    }

    struct Item: Equatable, Sendable {
        let action: Action
        let title: String
        let detail: String
        let systemImage: String
        let isEnabled: Bool
    }

    private let dictation: Dictation

    init(dictation: Dictation) {
        self.dictation = dictation
    }

    func templateItems(now: Date = .now) -> [Item] {
        let active = dictation.isRecording || dictation.isPaused
        let primaryTitle: String
        let primaryDetail: String
        let primaryImage: String
        if dictation.isRecording {
            primaryTitle = "Stop Ramble"
            primaryDetail = "Listening on this device"
            primaryImage = "stop.circle.fill"
        } else if dictation.isPaused {
            primaryTitle = "Finish Ramble"
            primaryDetail = "Paused — tap to save"
            primaryImage = "checkmark.circle.fill"
        } else {
            primaryTitle = "New Ramble"
            primaryDetail = "Tap to start hands-free dictation"
            primaryImage = "record.circle"
        }

        let continuable = dictation.latestContinuableTake(at: now)
        let continueEnabled = !active && continuable != nil
        let continueDetail: String
        if active {
            continueDetail = dictation.isPaused ? "Tap to resume" : "Tap to pause"
        } else if let continuable {
            let remaining = max(1, Int((RollingRamblePolicy.defaultContinuationWindow - now.timeIntervalSince(continuable.rollingUpdatedAt)) / 60))
            continueDetail = "Append to last take · \(remaining)m left"
        } else {
            continueDetail = "No recent take within 45 min"
        }

        return [
            Item(
                action: .newRamble,
                title: primaryTitle,
                detail: primaryDetail,
                systemImage: primaryImage,
                isEnabled: true
            ),
            Item(
                action: .continueLastRamble,
                title: active ? (dictation.isPaused ? "Resume" : "Pause") : "Continue Last Ramble",
                detail: continueDetail,
                systemImage: active ? (dictation.isPaused ? "play.circle.fill" : "pause.circle.fill") : "waveform.badge.plus",
                isEnabled: active || continueEnabled
            ),
        ]
    }

    func perform(_ action: Action, now: Date = .now) async {
        switch action {
        case .newRamble:
            if dictation.isRecording || dictation.isPaused {
                await dictation.finish()
            } else {
                await dictation.start()
            }
        case .continueLastRamble:
            if dictation.isRecording {
                dictation.pauseRecording(at: now)
            } else if dictation.isPaused {
                dictation.resumeRecording(at: now)
            } else {
                await dictation.continueLastTake(at: now)
            }
        }
    }
}

#if canImport(CarPlay)
/// Hands-free 2-block CarPlay template delegate. Compiles cleanly on iOS
/// without requiring special CarPlay entitlements during simulator CI builds.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var controller: CarPlayController?

    nonisolated func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        MainActor.assumeIsolated {
            self.interfaceController = interfaceController
            let ctrl = CarPlayController(dictation: AppModel.shared.dictation)
            self.controller = ctrl
            let template = self.buildTemplate(using: ctrl)
            interfaceController.setRootTemplate(template, animated: false) { _, _ in }
        }
    }

    nonisolated func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        MainActor.assumeIsolated {
            self.interfaceController = nil
            self.controller = nil
        }
    }

    private func buildTemplate(using controller: CarPlayController) -> CPListTemplate {
        let items = controller.templateItems().map { model -> CPListItem in
            let icon = UIImage(systemName: model.systemImage)
            let item = CPListItem(text: model.title, detailText: model.detail, image: icon)
            item.isEnabled = model.isEnabled
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    await controller.perform(model.action)
                    if let self, let ic = self.interfaceController {
                        let refreshed = self.buildTemplate(using: controller)
                        ic.setRootTemplate(refreshed, animated: false) { _, _ in }
                    }
                    completion()
                }
            }
            return item
        }
        let section = CPListSection(items: items)
        return CPListTemplate(title: "Ramble", sections: [section])
    }
}
#endif
