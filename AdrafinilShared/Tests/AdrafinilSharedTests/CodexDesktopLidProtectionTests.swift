import Foundation
import Testing
@testable import AdrafinilShared

@Suite("Codex Desktop lid protection")
struct CodexDesktopLidProtectionTests {
    final class FakeIdle: IdleSleepAsserting {
        private(set) var isHeld = false
        func acquire() {
            isHeld = true
        }

        func release() {
            isHeld = false
        }
    }

    final class FakeClamshell: ClamshellSleepControlling {
        private(set) var disabled = false
        func setDisabled(_ disabled: Bool) throws {
            self.disabled = disabled
        }
    }

    @Test
    func `guarded mode routes Desktop hooks to full sleep blocking and CLI hooks to telemetry`() {
        #expect(CodexHookRouting.disposition(
            closedLidExtensionEnabled: true,
            ownerArguments: ["codex", "app-server"],
        ) == .blocking)
        #expect(CodexHookRouting.disposition(
            closedLidExtensionEnabled: true,
            ownerArguments: ["codex"],
        ) == .telemetryOnly)
        #expect(CodexHookRouting.disposition(
            closedLidExtensionEnabled: true,
            ownerArguments: nil,
        ) == .telemetryOnly)
    }

    @Test
    func `a restored working Desktop hook keeps clamshell sleep disabled in guarded mode`() throws {
        let desktop = Assertion(
            key: "codex:desktop",
            tool: AgentKind.codex.rawValue,
            pid: 101,
            processName: "codex",
        )
        let cli = Assertion(
            key: "codex:cli",
            tool: AgentKind.codex.rawValue,
            pid: 202,
            processName: "codex",
        )
        let restored = CodexHookRouting.partitionRestored(
            [desktop, cli],
            closedLidExtensionEnabled: true,
            ownerArgumentsOf: { pid in
                pid == desktop.pid ? ["codex", "app-server"] : ["codex"]
            },
        )
        let idle = FakeIdle()
        let clamshell = FakeClamshell()
        let policy = SleepBlockPolicy(idle: idle, clamshell: clamshell)

        try policy.set(
            blocked: !restored.blocking.isEmpty,
            requiresIdleAssertion: !restored.blocking.isEmpty,
        )

        #expect(restored.blocking.map(\.key) == [desktop.key])
        #expect(restored.telemetryOnly.map(\.key) == [cli.key])
        #expect(policy.isBlocked)
        #expect(idle.isHeld)
        #expect(clamshell.disabled)
    }
}
