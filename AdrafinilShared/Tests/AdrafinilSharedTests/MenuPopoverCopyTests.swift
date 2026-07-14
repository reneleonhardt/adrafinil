import Foundation
import Testing

@Suite("Menu popover copy")
struct MenuPopoverCopyTests {
    private var source: String {
        get throws {
            let repo = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return try String(
                contentsOf: repo.appendingPathComponent("Adrafinil/App/MenuPopover.swift"),
                encoding: .utf8,
            )
        }
    }

    @Test
    func `live work is folded by agent rather than internal session count`() throws {
        let source = try source
        #expect(source.contains(#"agentSummary(activeAgents(in: s)) + " working""#))
        #expect(!source.contains(#""session" : "sessions") active"#))
        #expect(source.contains(#"agentSummary(status.detectedAgents) + " not working""#))
    }

    @Test
    func `aggregate Desktop fallback does not present a session row or duration`() throws {
        let source = try source
        #expect(source.contains("visibleAssertions = live.assertions.filter { !isAggregateDesktopObservation($0) }"))
        #expect(source.contains("assertion.isAggregateCodexDesktopObservation"))
    }

    @Test
    func `Codex sleep setting copy has no unactionable unreadable state`() throws {
        let source = try source
        #expect(source.contains("Enable ‘Prevent sleep while running’ in Codex to use lid extension."))
        #expect(!source.contains("Codex sleep prevention enabled"))
        #expect(!source.contains("Setting unreadable"))
    }

    @Test
    func `folded agent copy uses Claude and names detected agents while paused`() throws {
        let source = try source
        #expect(source.contains(#"agent == .claudeCode ? "Claude" : agent.displayName"#))
        #expect(source.contains(#"agentSummary(status.detectedAgents) + " can't keep your Mac awake until you resume""#))
    }

    @Test
    func `live timer is qualified and points to Codex for full duration`() throws {
        let source = try source
        #expect(source.contains("if isHold {"))
        #expect(source.contains(#"return now.timeIntervalSince(assertion.acquiredAt).compactDurationString"#))
        #expect(source.contains(#"return "Tracked for \(now.timeIntervalSince(assertion.acquiredAt).compactDurationString)""#))
        #expect(source.contains(#"$0.origin != .manual && $0.tool == AgentKind.codex.rawValue"#))
        #expect(source.contains(#"Full duration: Codex “Working for…”"#))
        #expect(source.contains("Text(trailingText)\n                    .lineLimit(1)"))
    }
}
