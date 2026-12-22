import DictationCore
import Foundation

/// Zero-network local installer and configuration bridge for OpenRamble's
/// bundled AI plugin (Antigravity, Claude Code, Codex).
///
/// Publishing by itself after every recording is gone from the app. A Mac where
/// it was turned on before still runs the bridge's `launchd` job, so the app
/// can see that and turn it off, and nothing else.
///
/// OpenRamble itself never touches the network here: it only reads/copies local
/// plugin files inside the user's home folder and invokes the bundled local
/// `openramble-bridge.py` script via `/usr/bin/python3`.
enum AIWorkflowBridge {
    enum DetectedAIApp: String, CaseIterable, Identifiable, Sendable {
        case antigravity
        case claude
        case codex

        var id: Self { self }

        var displayName: String {
            switch self {
            case .antigravity: return "Antigravity"
            case .claude: return "Claude"
            case .codex: return "Codex"
            }
        }
    }

    struct BridgeSnapshot: Equatable, Sendable {
        var detectedApps: [DetectedAIApp]
        var connectedApps: [DetectedAIApp]
        var isCLILinked: Bool
        var autoPublishEnabled: Bool
        var isPluginBundled: Bool

        var isConnected: Bool { !connectedApps.isEmpty }
    }

    enum Failure: LocalizedError {
        case missingBundledPlugin
        case scriptFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingBundledPlugin:
                return L10n.tr("This copy of Ramble does not include the AI plugin bundle.")
            case let .scriptFailed(detail):
                return detail
            }
        }
    }

    static let personalizePrompt = """
        Use openramble-personalize to build my dictionary. Check each available source I’ve authorized, \
        including my projects, notes, dictation corrections, messages, email and calendar. Follow pagination. \
        Look for people, clients, companies, projects, tools, acronyms and multilingual names. Keep the spelling \
        I use and add heard-as variants backed by examples. Skip secrets, ordinary phrases and uncertain guesses. \
        Preserve my rules and flag conflicts. Count distinct written terms separately from pronunciation variants. \
        Run openramble dictionary list --json before and after importing. Reconcile every candidate with the saved \
        entries and report source-coverage, gaps and skips. Keep the full dictionary local. For iPhone, use a \
        local QR only if it fits, otherwise prepare the complete JSON for AirDrop. Never shorten the list to fit.
        """

    private static let launchAgentRelativePath = "Library/LaunchAgents/is.waiwai.openramble.bridge.plist"

    static func bundledPluginDirectory(bundle: Bundle = .main) -> URL? {
        if let resource = bundle.resourceURL {
            let bundled = resource.appendingPathComponent("openramble", isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("plugin.json").path) {
                return bundled
            }
        }
        return nil
    }

    static func bundledBridgeScript(bundle: Bundle = .main) -> URL? {
        guard let dir = bundledPluginDirectory(bundle: bundle) else { return nil }
        let script = dir.appendingPathComponent("scripts/openramble-bridge.py")
        return FileManager.default.fileExists(atPath: script.path) ? script : nil
    }

    static func installedBridgeScript(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundle: Bundle = .main
    ) -> URL? {
        if let bundled = bundledBridgeScript(bundle: bundle) {
            return bundled
        }
        let installed = homeDirectory.appendingPathComponent(".gemini/config/plugins/openramble/scripts/openramble-bridge.py")
        if FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }
        let launcher = homeDirectory.appendingPathComponent(".local/bin/openramble-bridge")
        if FileManager.default.fileExists(atPath: launcher.path) {
            return launcher
        }
        return nil
    }

    static func inspect(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundle: Bundle = .main
    ) -> BridgeSnapshot {
        let fm = FileManager.default
        let detected = detectApps(homeDirectory: homeDirectory, fileManager: fm)
        let connected = detectConnectedApps(homeDirectory: homeDirectory, fileManager: fm)
        let cliLinked = CommandLineToolInstaller.installedLink(
            bundleURL: bundle.bundleURL,
            homeDirectory: homeDirectory
        ) != nil || fm.isExecutableFile(atPath: homeDirectory.appendingPathComponent(".local/bin/openramble").path)

        let plistURL = homeDirectory.appendingPathComponent(launchAgentRelativePath)
        let autoEnabled = fm.fileExists(atPath: plistURL.path)

        return BridgeSnapshot(
            detectedApps: detected,
            connectedApps: connected,
            isCLILinked: cliLinked,
            autoPublishEnabled: autoEnabled,
            isPluginBundled: bundledBridgeScript(bundle: bundle) != nil
        )
    }

    /// One-click setup for non-technical users: installs the `openramble` CLI
    /// link and installs the bundled OpenRamble plugin into Antigravity,
    /// Claude Code, and Codex with zero Terminal commands.
    @discardableResult
    static func connectAll(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundle: Bundle = .main
    ) throws -> BridgeSnapshot {
        // Install CLI link when running from a stable location (e.g. /Applications).
        // Ignore only when already running from a dev build without embedded CLI.
        do {
            _ = try CommandLineToolInstaller.install(
                bundleURL: bundle.bundleURL,
                homeDirectory: homeDirectory
            )
        } catch CommandLineToolInstaller.Failure.unstableLocation {
            throw CommandLineToolInstaller.Failure.unstableLocation
        } catch CommandLineToolInstaller.Failure.missingExecutable {
            // Dev/test bundle without embedded CLI; plugin copy still proceeds.
        }

        guard let script = installedBridgeScript(homeDirectory: homeDirectory, bundle: bundle) else {
            throw Failure.missingBundledPlugin
        }
        _ = try runPythonBridge(
            script: script,
            arguments: ["install-plugin", "--all"],
            homeDirectory: homeDirectory
        )
        return inspect(homeDirectory: homeDirectory, bundle: bundle)
    }

    /// Stops the job an earlier version registered. What it published stays
    /// where it was published.
    @discardableResult
    static func turnOffAutoPublish(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundle: Bundle = .main
    ) throws -> BridgeSnapshot {
        guard let script = installedBridgeScript(homeDirectory: homeDirectory, bundle: bundle) else {
            throw Failure.missingBundledPlugin
        }
        _ = try runPythonBridge(script: script, arguments: ["disable"], homeDirectory: homeDirectory)
        return inspect(homeDirectory: homeDirectory, bundle: bundle)
    }

    private static func detectApps(homeDirectory: URL, fileManager fm: FileManager) -> [DetectedAIApp] {
        var found: [DetectedAIApp] = []
        let agyChecks = [
            homeDirectory.appendingPathComponent(".gemini/config").path,
            homeDirectory.appendingPathComponent(".local/bin/agy").path,
            "/Applications/Antigravity.app",
        ]
        if agyChecks.contains(where: { fm.fileExists(atPath: $0) }) {
            found.append(.antigravity)
        }

        let claudeChecks = [
            homeDirectory.appendingPathComponent(".claude").path,
            homeDirectory.appendingPathComponent(".codex/bin/claude").path,
            "/Applications/Claude.app",
        ]
        if claudeChecks.contains(where: { fm.fileExists(atPath: $0) }) {
            found.append(.claude)
        }

        let codexChecks = [
            homeDirectory.appendingPathComponent(".codex").path,
            homeDirectory.appendingPathComponent(".agents").path,
            "/Applications/Codex.app",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        ]
        if codexChecks.contains(where: { fm.fileExists(atPath: $0) }) {
            found.append(.codex)
        }
        return found
    }

    private static func detectConnectedApps(homeDirectory: URL, fileManager fm: FileManager) -> [DetectedAIApp] {
        var connected: [DetectedAIApp] = []
        if fm.fileExists(atPath: homeDirectory.appendingPathComponent(".gemini/config/plugins/openramble/plugin.json").path) {
            connected.append(.antigravity)
        }
        if fm.fileExists(atPath: homeDirectory.appendingPathComponent(".claude/skills/openramble-personalize/SKILL.md").path) {
            connected.append(.claude)
        }
        if fm.fileExists(atPath: homeDirectory.appendingPathComponent(".agents/skills/openramble-personalize/SKILL.md").path) {
            connected.append(.codex)
        }
        return connected
    }

    private static func runPythonBridge(
        script: URL,
        arguments: [String],
        homeDirectory: URL
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path] + arguments

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homeDirectory.path
        let extraPaths = [
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".codex/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (extraPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
        process.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let outText = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.scriptFailed(detail.isEmpty ? L10n.tr("Could not update AI workflow settings.") : detail)
        }
        return outText
    }
}
