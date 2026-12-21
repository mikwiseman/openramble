import AppKit
import SwiftUI
import XCTest

@MainActor
final class AIWorkflowBridgeTests: XCTestCase {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openramble-ai-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testInspectReadsBridgeConfigStateAndConnectedApps() throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let fm = FileManager.default
        let agyPlugin = tempHome.appendingPathComponent(".gemini/config/plugins/openramble", isDirectory: true)
        try fm.createDirectory(at: agyPlugin, withIntermediateDirectories: true)
        try Data("{\"name\":\"openramble\"}".utf8).write(to: agyPlugin.appendingPathComponent("plugin.json"))

        let bridgeDir = tempHome.appendingPathComponent(".openramble/bridge", isDirectory: true)
        try fm.createDirectory(at: bridgeDir, withIntermediateDirectories: true)
        try Data("""
        {"target":"codex-sites","openLink":true}
        """.utf8).write(to: bridgeDir.appendingPathComponent("config.json"))
        try Data("""
        {"seenIds":["1"],"published":{"1":{"id":"1","target":"codex-sites","url":"https://sites.example.com/demo","publishedAt":"2026-12-03T06:00:00Z"}}}
        """.utf8).write(to: bridgeDir.appendingPathComponent("state.json"))

        let launchAgents = tempHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try fm.createDirectory(at: launchAgents, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: launchAgents.appendingPathComponent("is.waiwai.openramble.bridge.plist"))

        let snapshot = AIWorkflowBridge.inspect(homeDirectory: tempHome)
        XCTAssertTrue(snapshot.connectedApps.contains(.antigravity))
        XCTAssertTrue(snapshot.autoPublishEnabled)
        XCTAssertEqual(snapshot.target, .codexSites)
        XCTAssertTrue(snapshot.openLinkAutomatically)
        XCTAssertEqual(snapshot.lastPublishedURL, "https://sites.example.com/demo")
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("openramble-personalize"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("source-coverage"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("distinct written"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("dictionary list --json"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("AirDrop"))
    }

    func testMeetingStoreMarkCompletedWritesHiddenMarkerWithoutPollutingList() throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let store = MeetingStore(root: tempHome.appendingPathComponent("Recordings", isDirectory: true))
        let id = UUID()
        store.markCompleted(id)
        let marker = tempHome.appendingPathComponent("Recordings/.last-completed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(store.list().isEmpty)
    }

    func testAIWorkflowSettingsViewRendersCleanly() throws {
        let activeSnapshot = AIWorkflowBridge.BridgeSnapshot(
            detectedApps: [.antigravity, .claude, .codex],
            connectedApps: [.antigravity, .claude, .codex],
            isCLILinked: true,
            autoPublishEnabled: true,
            target: .codexSites,
            openLinkAutomatically: true,
            lastPublishedURL: "https://sites.example.com/meeting",
            lastPublishedTarget: "codex-sites",
            isPluginBundled: true
        )
        let view = AIWorkflowSettings(snapshot: activeSnapshot, refreshOnAppear: false).frame(width: 680)
        let size = NSHostingView(rootView: view).fittingSize
        XCTAssertEqual(size.width, 680, accuracy: 1)
        XCTAssertGreaterThan(size.height, 220)

        let onboardingRow = AIQuickConnectRow(snapshot: activeSnapshot, refreshOnAppear: false).frame(width: 520)
        let rowSize = NSHostingView(rootView: onboardingRow).fittingSize
        XCTAssertGreaterThan(rowSize.height, 24)

        if let outDir = ProcessInfo.processInfo.environment["OPENRAMBLE_RENDER_AI_SHOTS"] {
            let dir = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try renderSnapshot(view.padding(24).background(Color(nsColor: .windowBackgroundColor)), width: 728, height: size.height + 48, to: dir.appending(path: "ai-workflow-settings.png"))
            try renderSnapshot(onboardingRow.padding(20).background(Color(nsColor: .windowBackgroundColor)), width: 560, height: rowSize.height + 40, to: dir.appending(path: "ai-quick-connect.png"))
        }
    }

    private func renderSnapshot<V: View>(_ view: V, width: CGFloat, height: CGFloat, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: url)
            }
        }
    }
}
