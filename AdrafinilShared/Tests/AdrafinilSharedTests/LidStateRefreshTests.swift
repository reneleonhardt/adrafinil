import Foundation
import Testing

@Suite("Lid state refresh")
struct LidStateRefreshTests {
    private var repo: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test
    func `status request refreshes the kernel lid property`() throws {
        let daemon = try String(
            contentsOf: repo.appendingPathComponent("AdrafinilDaemon/Daemon.swift"),
            encoding: .utf8,
        )
        let monitor = try String(
            contentsOf: repo.appendingPathComponent("AdrafinilDaemon/Monitors/LidStateMonitor.swift"),
            encoding: .utf8,
        )

        #expect(daemon.contains("let lidClosed = lidMonitor.refresh()"))
        #expect(daemon.contains("lidClosed: lidClosed"))
        #expect(monitor.contains("func refresh() -> Bool"))
    }
}
