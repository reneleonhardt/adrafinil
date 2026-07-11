import Foundation

public enum CodexHookDisposition: Equatable, Sendable {
    case blocking
    case telemetryOnly
}

/// Keeps Desktop's task-scoped hooks authoritative while the guarded CLI observer is enabled.
/// An unreadable owner fails closed to telemetry rather than reviving ambiguous CLI hook holds.
public enum CodexHookRouting {
    public struct RestoredPartition {
        public let blocking: [Assertion]
        public let telemetryOnly: [Assertion]
    }

    public static func disposition(
        closedLidExtensionEnabled: Bool,
        ownerArguments: [String]?,
    ) -> CodexHookDisposition {
        guard closedLidExtensionEnabled else { return .blocking }
        guard let ownerArguments else { return .telemetryOnly }
        return ownerArguments.dropFirst().contains("app-server") ? .blocking : .telemetryOnly
    }

    public static func partitionRestored(
        _ assertions: [Assertion],
        closedLidExtensionEnabled: Bool,
        ownerArgumentsOf: (pid_t) -> [String]?,
    ) -> RestoredPartition {
        var blocking: [Assertion] = []
        var telemetryOnly: [Assertion] = []
        for assertion in assertions where assertion.origin != .observedCodex {
            let isCodexHook = assertion.tool == AgentKind.codex.rawValue && assertion.origin == .hook
            let disposition = isCodexHook
                ? disposition(
                    closedLidExtensionEnabled: closedLidExtensionEnabled,
                    ownerArguments: assertion.pid > 0 ? ownerArgumentsOf(assertion.pid) : nil,
                )
                : .blocking
            if disposition == .blocking {
                blocking.append(assertion)
            } else {
                telemetryOnly.append(assertion)
            }
        }
        return RestoredPartition(blocking: blocking, telemetryOnly: telemetryOnly)
    }
}
