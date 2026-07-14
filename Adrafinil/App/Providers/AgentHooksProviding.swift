import AdrafinilShared
import AppKit
import Foundation
import Observation
import OSLog

/// The app-wide settings source of truth. Setup is hosted in a separate AppKit window, so keeping
/// this shared prevents a successful Codex connection there from leaving SwiftUI's root state stale.
@MainActor
@Observable
final class AppSettingsStore {
    static let shared = AppSettingsStore()
    var settings = AdrafinilSettings.load()
    private init() {}
}

/// Keeps the persisted observer preference aligned with the user's Codex connection without making
/// Codex's native sleep setting a second source of truth. The daemon still requires a verified live
/// power assertion before it blocks sleep.
@MainActor
enum CodexLidExtensionSettingsSync {
    private static let log = Logger(subsystem: AdrafinilConstants.appBundleID, category: "CodexSettings")

    static func settingsForLaunch(isConnected: Bool) -> AdrafinilSettings {
        let current = AdrafinilSettings.load()
        let enabled = CodexLidExtensionConfiguration.onLaunch(
            current: current.codexClosedLidExtensionEnabled,
            isConnected: isConnected,
        )
        guard enabled != current.codexClosedLidExtensionEnabled else { return current }

        var updated = current
        updated.codexClosedLidExtensionEnabled = enabled
        do {
            try updated.save()
            Task { try? await DaemonClient.shared.reloadSettings() }
            return updated
        } catch {
            log.error("Couldn't enable the Codex lid extension during launch migration: \(error.localizedDescription, privacy: .public)")
            return current
        }
    }

    static func applyConnectionChange(for kind: AgentKind, isConnected: Bool) throws {
        guard kind == .codex else { return }
        var settings = AdrafinilSettings.load()
        let enabled = CodexLidExtensionConfiguration.afterConnectionChange(isConnected: isConnected)
        guard enabled != settings.codexClosedLidExtensionEnabled else { return }

        settings.codexClosedLidExtensionEnabled = enabled
        try settings.save()
        AppSettingsStore.shared.settings = settings
        Task { try? await DaemonClient.shared.reloadSettings() }
    }
}

/// Hook install/inspect operations for the Agents settings tab and the installer's agent list.
/// Live wraps `HookInstaller` + `CLISymlinker`; previews inject canned install states.
@MainActor
protocol AgentHooksProviding {
    func detectedAgents() -> [AgentKind]
    func installState(for kind: AgentKind) -> HookInstallState
    func install(for kind: AgentKind) throws
    func uninstall(for kind: AgentKind) throws
    /// Reveals the agent's hook config (or its parent dir) in Finder.
    func revealConfig(for kind: AgentKind)

    /// Whether the user has trusted Adrafinil's Codex hooks (Codex gates hook execution behind a
    /// per-handler `/hooks` approval). Best-effort, read from `~/.codex/config.toml`. Only meaningful
    /// for Codex; callers gate on `kind == .codex`.
    func codexTrustStatus() -> CodexHookTrust.Status
    func codexSleepPreventionStatus() -> CodexSleepPrevention.Status

    // MCP server registration — a separate capability from hooks. Hooks track when an agent works;
    // the MCP server lets it deliberately hold sleep past its turn. Only verified agents support it.
    func mcpSupported(for kind: AgentKind) -> Bool
    func mcpState(for kind: AgentKind) -> HookInstallState
    func installMCP(for kind: AgentKind) throws
    func uninstallMCP(for kind: AgentKind) throws

    // Background-shell hook — the opt-in that keeps the Mac awake while a `run_in_background` command
    // an agent launched keeps running. Toggled globally (Safety tab), applied per detected agent.
    func backgroundHoldSupported(for kind: AgentKind) -> Bool
    func installBackgroundHold(for kind: AgentKind) throws
    func uninstallBackgroundHold(for kind: AgentKind) throws
}

@MainActor
struct LiveAgentHooksProvider: AgentHooksProviding {
    private let log = Logger(subsystem: AdrafinilConstants.appBundleID, category: "AgentHooks")

    private var installer: HookInstaller {
        HookInstaller(cliPath: CLISymlinker.hookCLIPath)
    }

    func detectedAgents() -> [AgentKind] {
        HookInstaller.detectedAgents()
    }
    func installState(for kind: AgentKind) -> HookInstallState {
        installer.installState(for: kind)
    }
    func install(for kind: AgentKind) throws {
        try applyHookConnectionChange(for: kind, isConnected: true) {
            _ = try installer.install(for: kind, dryRun: false)
        }
        // The core install rewrites the agent's hook set, and a preceding disconnect stripped every
        // Adrafinil handler — including the separately-toggled background-shell hook. Re-apply it here
        // when the setting is on, so reconnecting an agent doesn't silently drop background-shell
        // keep-awake. (Settings are persisted synchronously on toggle, so this reads the live value.)
        if AdrafinilSettings.load().keepAwakeForBackgroundBash, installer.supportsBackgroundHold(for: kind) {
            _ = try? installer.installBackgroundHold(for: kind)
        }
    }
    func uninstall(for kind: AgentKind) throws {
        try applyHookConnectionChange(for: kind, isConnected: false) {
            _ = try installer.uninstall(for: kind)
        }
    }

    /// Keep the hook and guarded-observer sides of the Codex toggle consistent. Persist the user's
    /// intent first; if the hook write then fails, restore the previous preference before surfacing
    /// the original hook error.
    private func applyHookConnectionChange(
        for kind: AgentKind,
        isConnected: Bool,
        operation: () throws -> Void,
    ) throws {
        guard kind == .codex else {
            try operation()
            return
        }
        let previous = AdrafinilSettings.load().codexClosedLidExtensionEnabled
        try CodexLidExtensionSettingsSync.applyConnectionChange(for: kind, isConnected: isConnected)
        do {
            try operation()
        } catch {
            do {
                try CodexLidExtensionSettingsSync.applyConnectionChange(for: kind, isConnected: previous)
            } catch let rollbackError {
                log.error("Couldn't roll back Codex observer configuration after a hook error: \(rollbackError.localizedDescription, privacy: .public)")
            }
            throw error
        }
    }

    func codexTrustStatus() -> CodexHookTrust.Status {
        CodexHookTrust.status(homeRoot: NSHomeDirectory())
    }

    func codexSleepPreventionStatus() -> CodexSleepPrevention.Status {
        CodexSleepPrevention.status(homeRoot: NSHomeDirectory())
    }

    func mcpSupported(for kind: AgentKind) -> Bool {
        installer.supportsMCP(for: kind)
    }
    func mcpState(for kind: AgentKind) -> HookInstallState {
        installer.mcpState(for: kind)
    }
    func installMCP(for kind: AgentKind) throws {
        try installer.installMCP(for: kind)
    }
    func uninstallMCP(for kind: AgentKind) throws {
        try installer.uninstallMCP(for: kind)
    }

    func backgroundHoldSupported(for kind: AgentKind) -> Bool {
        installer.supportsBackgroundHold(for: kind)
    }
    func installBackgroundHold(for kind: AgentKind) throws {
        try installer.installBackgroundHold(for: kind)
    }
    func uninstallBackgroundHold(for kind: AgentKind) throws {
        try installer.uninstallBackgroundHold(for: kind)
    }

    func revealConfig(for kind: AgentKind) {
        // The path comes from the integration itself, so this can't drift from where the
        // installer actually writes.
        let fm = FileManager.default
        let path = installer.configPath(for: kind)
        if fm.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return
        }
        let dir = (path as NSString).deletingLastPathComponent
        if fm.fileExists(atPath: dir) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)])
        }
    }
}

#if DEBUG
    /// A canned `AgentHooksProviding` for previews/gallery. Toggling install just flips the in-memory
    /// state so the row's chip updates live.
    @MainActor
    final class PreviewAgentHooksProvider: AgentHooksProviding {
        private var states: [(kind: AgentKind, state: HookInstallState)]
        /// MCP registration state per agent, mirroring the live installer's separate capability.
        private var mcpStates: [AgentKind: HookInstallState] = [
            .claudeCode: .installed,
            .geminiCLI: .notInstalled,
        ]
        /// Agents the preview reports as MCP-capable (matches the device-verified set in the shared
        /// package — Cursor/Gemini are gated off until verified, so only Claude Code qualifies).
        private let mcpCapable: Set<AgentKind> = [.claudeCode]

        /// Canned Codex trust status for previews; the trust screen flips this on "Re-check".
        var codexTrust: CodexHookTrust.Status = .untrusted

        init(_ states: [(AgentKind, HookInstallState)] = PreviewAgentHooksProvider.defaultStates) {
            self.states = states.map { (kind: $0.0, state: $0.1) }
        }

        static let defaultStates: [(AgentKind, HookInstallState)] = [
            (.claudeCode, .installed),
            (.codex, .installed),
            (.cursor, .notInstalled),
            (.geminiCLI, .modifiedExternally),
            (.aider, .notInstalled),
        ]

        func detectedAgents() -> [AgentKind] {
            states.map(\.kind)
        }
        func installState(for kind: AgentKind) -> HookInstallState {
            states.first { $0.kind == kind }?.state ?? .notInstalled
        }
        func install(for kind: AgentKind) throws {
            setState(.installed, for: kind)
        }
        func uninstall(for kind: AgentKind) throws {
            setState(.notInstalled, for: kind)
        }
        func revealConfig(for _: AgentKind) {}

        func codexTrustStatus() -> CodexHookTrust.Status {
            codexTrust
        }

        func codexSleepPreventionStatus() -> CodexSleepPrevention.Status {
            .enabled
        }

        func mcpSupported(for kind: AgentKind) -> Bool {
            mcpCapable.contains(kind)
        }
        func mcpState(for kind: AgentKind) -> HookInstallState {
            mcpStates[kind] ?? .notInstalled
        }
        func installMCP(for kind: AgentKind) throws {
            mcpStates[kind] = .installed
        }
        func uninstallMCP(for kind: AgentKind) throws {
            mcpStates[kind] = .notInstalled
        }

        func backgroundHoldSupported(for kind: AgentKind) -> Bool {
            // Mirrors the device-verified set — Claude Code is the only agent with a clean
            // `run_in_background` pre-tool signal.
            kind == .claudeCode
        }
        func installBackgroundHold(for _: AgentKind) throws {}
        func uninstallBackgroundHold(for _: AgentKind) throws {}

        private func setState(_ state: HookInstallState, for kind: AgentKind) {
            if let i = states.firstIndex(where: { $0.kind == kind }) { states[i].state = state }
        }
    }
#endif
