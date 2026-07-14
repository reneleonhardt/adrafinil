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
    func `direct Codex CLI assertion with an unverified name is rejected`() {
        let observed = CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100, name: "unverified assertion")],
            processes: [process(100, path: "/opt/homebrew/bin/codex", arguments: ["codex"])],
            hookPIDs: [],
        )

        #expect(observed.isEmpty)
    }

    @Test
    func `direct Codex CLI assertion with unresolved arguments is rejected`() {
        let observed = CodexAssertionClassifier.classify(
            assertions: [assertion(pid: 100)],
            processes: [process(100, path: "/opt/homebrew/bin/codex")],
            hookPIDs: [],
        )

        #expect(observed.isEmpty)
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
    func `supported ChatGPT Desktop assertions produce one aggregate observation without hooks`() {
        let assertions = [
            assertion(pid: 100, type: "NoIdleSleepAssertion", name: "Electron"),
            assertion(pid: 100, id: "43", type: "NoIdleSleepAssertion", name: "Electron"),
        ]
        let processes = [
            process(100, path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(
                200,
                parent: 100,
                path: "/Applications/ChatGPT.app/Contents/Resources/codex",
                arguments: ["codex", "app-server"],
            ),
        ]

        #expect(CodexAssertionClassifier.classify(
            assertions: assertions,
            processes: processes,
            hookPIDs: [],
            supportedDesktopOwnerPIDs: [100],
        ) == [
            ObservedCodexAssertion(
                key: "observed:codex-desktop:100",
                ownerPID: 100,
                processName: "Codex Desktop",
            ),
        ])
    }

    @Test
    func `active Desktop hook suppresses aggregate fallback`() {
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

        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion],
            processes: processes,
            hookPIDs: [200],
            supportedDesktopOwnerPIDs: [100],
        ).isEmpty)
    }

    @Test
    func `unverified ChatGPT Desktop assertion remains rejected`() {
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

        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion],
            processes: processes,
            hookPIDs: [],
            supportedDesktopOwnerPIDs: [],
        ).isEmpty)
        #expect(CodexAssertionClassifier.hasUnsupportedDesktopFingerprint(
            assertions: [assertion], processes: processes,
        ))
    }

    @Test
    func `only the verified ChatGPT Desktop build enables aggregate observation`() {
        #expect(CodexAssertionClassifier.isSupportedDesktopBuild(
            bundleIdentifier: "com.openai.codex", version: "26.707.72221", build: "5307",
        ))
        #expect(!CodexAssertionClassifier.isSupportedDesktopBuild(
            bundleIdentifier: "com.openai.chatgpt", version: "26.707.72221", build: "5307",
        ))
        #expect(!CodexAssertionClassifier.isSupportedDesktopBuild(
            bundleIdentifier: "com.openai.codex", version: "26.707.72222", build: "5307",
        ))
        #expect(!CodexAssertionClassifier.isSupportedDesktopBuild(
            bundleIdentifier: "com.openai.codex", version: "26.707.72221", build: "5308",
        ))
    }

    @Test
    func `supported owner PID cannot enable a ChatGPT path outside Applications`() {
        let assertion = assertion(pid: 100, type: "NoIdleSleepAssertion", name: "Electron")
        let processes = [
            process(100, path: "/tmp/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(
                200,
                parent: 100,
                path: "/tmp/ChatGPT.app/Contents/Resources/codex",
                arguments: ["codex", "app-server"],
            ),
        ]

        #expect(CodexAssertionClassifier.classify(
            assertions: [assertion],
            processes: processes,
            hookPIDs: [],
            supportedDesktopOwnerPIDs: [100],
        ).isEmpty)
    }

    @Test
    func `supported CLI and Desktop observations coexist`() {
        let cliAssertion = assertion(pid: 100)
        let desktopAssertion = assertion(pid: 200, id: "84", type: "NoIdleSleepAssertion", name: "Electron")
        let processes = [
            process(100, path: "/opt/homebrew/bin/codex", arguments: ["codex"]),
            process(200, path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(
                201,
                parent: 200,
                path: "/Applications/ChatGPT.app/Contents/Resources/codex",
                arguments: ["codex", "app-server"],
            ),
        ]

        #expect(CodexAssertionClassifier.classify(
            assertions: [cliAssertion, desktopAssertion],
            processes: processes,
            hookPIDs: [],
            supportedDesktopOwnerPIDs: [200],
        ) == [
            ObservedCodexAssertion(key: "observed:codex:100:42", ownerPID: 100, processName: "codex"),
            ObservedCodexAssertion(
                key: "observed:codex-desktop:200",
                ownerPID: 200,
                processName: "Codex Desktop",
            ),
        ])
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

    @Test
    func `sample watchdog fails closed without overlapping reads or accepting stale completion`() {
        var watchdog = CodexObservationSampleWatchdog()

        guard let stalled = watchdog.begin() else {
            Issue.record("Expected the first sample to start")
            return
        }
        #expect(watchdog.begin() == nil)

        #expect(watchdog.markTimedOut(stalled) == true)
        #expect(watchdog.begin() == nil)
        #expect(watchdog.complete(stalled) == false)

        #expect(watchdog.begin() != nil)
    }
}
