import XCTest

@MainActor
final class AIWorkflowBridgeTests: XCTestCase {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openramble-ai-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testInspectFindsConnectedAppsAndAnAutoPublishLeftOn() throws {
        let tempHome = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let fm = FileManager.default
        let agyPlugin = tempHome.appendingPathComponent(".gemini/config/plugins/openramble", isDirectory: true)
        try fm.createDirectory(at: agyPlugin, withIntermediateDirectories: true)
        try Data("{\"name\":\"openramble\"}".utf8).write(to: agyPlugin.appendingPathComponent("plugin.json"))

        XCTAssertFalse(AIWorkflowBridge.inspect(homeDirectory: tempHome).autoPublishEnabled)

        // The job an earlier version registered is still there to be turned off.
        let launchAgents = tempHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try fm.createDirectory(at: launchAgents, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: launchAgents.appendingPathComponent("is.waiwai.openramble.bridge.plist"))

        let snapshot = AIWorkflowBridge.inspect(homeDirectory: tempHome)
        XCTAssertTrue(snapshot.connectedApps.contains(.antigravity))
        XCTAssertTrue(snapshot.autoPublishEnabled)
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("openramble-personalize"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("source-coverage"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("distinct written"))
        XCTAssertTrue(AIWorkflowBridge.personalizePrompt.contains("dictionary list --json"))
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
}
