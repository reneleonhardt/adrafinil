import Foundation
import Testing
@testable import AdrafinilShared

@Suite("Codex assertion observation")
struct CodexAssertionObservationTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func assertion(
        pid: pid_t,
        id: String = "42",
        type: String = "PreventUserIdleSystemSleep",
        name: String = "codex turn",
    ) -> PowerAssertionRecord {
        PowerAssertionRecord(ownerPID: pid, assertionID: id, type: type, name: name)
    }

    private func process(
        _ pid: pid_t,
        parent: pid_t = 1,
        path: String,
        arguments: [String] = [],
    ) -> ProcessSnapshot {
        ProcessSnapshot(pid: pid, parentPID: parent, executablePath: path, arguments: arguments)
    }

    @Test
    func `direct Codex CLI assertion is recognized without hooks`() {
        let observed = CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100)],
            processes: [process(100, path: "/opt/homebrew/bin/codex", arguments: ["codex"])],
            hookPIDs: [],
        )

        #expect(observed == [
            ObservedCodexAssertion(key: "observed:codex:100:42", ownerPID: 100, processName: "codex"),
        ])
    }

    @Test
    func `unverified assertion-owning child of Codex is rejected`() {
        let observed = CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 101, name: "caffeinate command-line tool")],
            processes: [
                process(100, path: "/opt/homebrew/bin/codex", arguments: ["codex"]),
                process(101, parent: 100, path: "/usr/bin/caffeinate", arguments: ["caffeinate", "-i"]),
            ],
            hookPIDs: [],
        )

        #expect(observed.isEmpty)
    }

    @Test
    func `long-lived Codex app server owner is rejected`() {
        let observed = CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100)],
            processes: [process(
                100,
                path: "/Applications/Codex.app/Contents/Resources/codex",
                arguments: ["codex", "app-server"],
            )],
            hookPIDs: [],
        )

        #expect(observed.isEmpty)
    }

    @Test
    func `generic ChatGPT Electron assertion is rejected even with same-family hook`() {
        let assertion = assertion(pid: 100, type: "NoIdleSleepAssertion", name: "Electron")
        let processes = [
            process(100, path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(
                200,
                parent: 100,
                path: "/Applications/ChatGPT.app/Contents/Resources/codex",
                arguments: ["codex", "app-server"],
            ),
        ]

        #expect(CodexAssertionClassifier.classify(assertions: [assertion], processes: processes, hookPIDs: []).isEmpty)
        #expect(CodexAssertionClassifier.classify(assertions: [assertion], processes: processes, hookPIDs: [200]).isEmpty)
        #expect(CodexAssertionClassifier.classify(assertions: [assertion], processes: processes, hookPIDs: [999]).isEmpty)
        #expect(CodexAssertionClassifier.hasUnsupportedDesktopFingerprint(
            assertions: [assertion], processes: processes,
        ))
    }

    @Test
    func `unrelated Electron and display-only assertions are rejected`() {
        let processes = [process(100, path: "/Applications/Other.app/Contents/MacOS/Other")]

        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100, type: "NoIdleSleepAssertion", name: "Electron")],
            processes: processes,
            hookPIDs: [100],
        ).isEmpty)
        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100, type: "PreventUserIdleDisplaySleep")],
            processes: [process(100, path: "/opt/homebrew/bin/codex")],
            hookPIDs: [],
        ).isEmpty)
        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100, type: "NoIdleSleepAssertion", name: "Electron")],
            processes: [process(100, path: "/opt/homebrew/bin/codex")],
            hookPIDs: [],
        ).isEmpty)
        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100, type: "PreventSystemSleep")],
            processes: [process(100, path: "/opt/homebrew/bin/codex")],
            hookPIDs: [],
        ).isEmpty)
    }

    @Test
    func `missing owner and cyclic parent data fail closed`() {
        #expect(CodexAssertionClassifier.classify(assertions: [assertion(pid: 404)], processes: [], hookPIDs: []).isEmpty)
        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100)],
            processes: [
                process(100, parent: 101, path: "/usr/bin/caffeinate"),
                process(101, parent: 100, path: "/usr/bin/zsh"),
            ],
            hookPIDs: [],
        ).isEmpty)
    }

    @Test
    func `reconciler requires two sightings and two absences`() {
        var reconciler = CodexObservationReconciler()
        let observed = ObservedCodexAssertion(key: "observed:codex:100:42", ownerPID: 100, processName: "codex")

        #expect(reconciler.consume(.success([observed]), at: t0).isEmpty)
        #expect(reconciler.consume(.success([observed]), at: t0.addingTimeInterval(2)) == [observed])
        #expect(reconciler.consume(.success([]), at: t0.addingTimeInterval(4)) == [observed])
        #expect(reconciler.consume(.success([]), at: t0.addingTimeInterval(6)).isEmpty)
    }

    @Test
    func `reconciler tracks concurrent keys independently`() {
        var reconciler = CodexObservationReconciler()
        let a = ObservedCodexAssertion(key: "a", ownerPID: 100, processName: "codex")
        let b = ObservedCodexAssertion(key: "b", ownerPID: 200, processName: "codex")

        _ = reconciler.consume(.success([a, b]), at: t0)
        #expect(reconciler.consume(.success([a, b]), at: t0.addingTimeInterval(2)) == [a, b])
        _ = reconciler.consume(.success([b]), at: t0.addingTimeInterval(4))
        #expect(reconciler.consume(.success([b]), at: t0.addingTimeInterval(6)) == [b])
    }

    @Test
    func `failed reads never arm and expire active observations after ten seconds`() {
        var reconciler = CodexObservationReconciler()
        let observed = ObservedCodexAssertion(key: "a", ownerPID: 100, processName: "codex")

        #expect(reconciler.consume(.failure, at: t0).isEmpty)
        _ = reconciler.consume(.success([observed]), at: t0)
        _ = reconciler.consume(.success([observed]), at: t0.addingTimeInterval(2))
        #expect(reconciler.consume(.failure, at: t0.addingTimeInterval(9)) == [observed])
        #expect(reconciler.consume(.failure, at: t0.addingTimeInterval(12)).isEmpty)
    }
}
