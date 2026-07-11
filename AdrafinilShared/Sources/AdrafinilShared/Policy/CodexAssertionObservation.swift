import Darwin
import Foundation

/// One entry from `IOPMCopyAssertionsByProcess`, normalized for pure classification and tests.
public struct PowerAssertionRecord: Sendable, Hashable {
    public let ownerPID: pid_t
    public let assertionID: String
    public let type: String
    public let name: String

    public init(ownerPID: pid_t, assertionID: String, type: String, name: String) {
        self.ownerPID = ownerPID
        self.assertionID = assertionID
        self.type = type
        self.name = name
    }
}

/// The process facts needed to associate a power assertion with Codex without live process reads.
public struct ProcessSnapshot: Sendable, Hashable {
    public let pid: pid_t
    public let parentPID: pid_t
    public let executablePath: String
    public let arguments: [String]

    public init(pid: pid_t, parentPID: pid_t, executablePath: String, arguments: [String]) {
        self.pid = pid
        self.parentPID = parentPID
        self.executablePath = executablePath
        self.arguments = arguments
    }
}

/// A positively identified Codex power assertion. Stable by owner PID + IOPM assertion id.
public struct ObservedCodexAssertion: Sendable, Hashable {
    public let key: String
    public let ownerPID: pid_t
    public let processName: String

    public init(key: String, ownerPID: pid_t, processName: String) {
        self.key = key
        self.ownerPID = ownerPID
        self.processName = processName
    }
}

/// Fail-closed matching of macOS power assertions to Codex Desktop/CLI process families.
public enum CodexAssertionClassifier {
    public static func classify(
        assertions: [PowerAssertionRecord],
        processes: [ProcessSnapshot],
        hookPIDs _: Set<pid_t>,
    ) -> Set<ObservedCodexAssertion> {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var result: Set<ObservedCodexAssertion> = []

        for assertion in assertions {
            guard assertion.ownerPID > 0,
                  !assertion.assertionID.isEmpty,
                  assertion.type == "PreventUserIdleSystemSleep",
                  let owner = byPID[assertion.ownerPID] else { continue }

            // Only the verified direct-owner shape is enabled. Descendant tools (shells,
            // caffeinate, user commands) need their own lifecycle-tested fingerprint first.
            let directCodexFamily = isCodexProcess(owner) && !owner.arguments.contains("app-server")
            // Generic ChatGPT/Codex Desktop `Electron` assertions are deliberately unsupported:
            // the app-server PID is long-lived, so a missed hook release cannot prove a hook is
            // still current. Enabling that shape would turn one stale hook into an indefinite hold.
            guard directCodexFamily else { continue }

            result.insert(ObservedCodexAssertion(
                key: "observed:codex:\(assertion.ownerPID):\(assertion.assertionID)",
                ownerPID: assertion.ownerPID,
                processName: "codex",
            ))
        }
        return result
    }

    /// Detects the known Desktop shape for diagnostics only. It is never returned by `classify`:
    /// the generic Electron assertion cannot safely identify a particular Codex turn.
    public static func hasUnsupportedDesktopFingerprint(
        assertions: [PowerAssertionRecord],
        processes: [ProcessSnapshot],
    ) -> Bool {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return assertions.contains { assertion in
            guard assertion.type == "NoIdleSleepAssertion", assertion.name == "Electron",
                  let owner = byPID[assertion.ownerPID] else { return false }
            let path = owner.executablePath.lowercased()
            guard path.contains("/chatgpt.app/contents/macos/chatgpt")
                || path.contains("/codex.app/contents/macos/codex") else { return false }
            return processes.contains { process in
                isCodexProcess(process) && process.arguments.contains("app-server")
                    && ancestorChain(from: process.pid, in: byPID).contains(where: { $0.pid == owner.pid })
            }
        }
    }

    private static func isCodexProcess(_ process: ProcessSnapshot) -> Bool {
        let basename = (process.executablePath as NSString).lastPathComponent.lowercased()
        return basename == "codex"
            || basename.hasPrefix("codex-aarch64-")
            || basename.hasPrefix("codex-x86_64-")
    }

    private static func ancestorChain(
        from startPID: pid_t,
        in byPID: [pid_t: ProcessSnapshot],
    ) -> [ProcessSnapshot] {
        var chain: [ProcessSnapshot] = []
        var seen: Set<pid_t> = []
        var pid = startPID
        while pid > 0, seen.insert(pid).inserted, let process = byPID[pid] {
            chain.append(process)
            guard process.parentPID != pid else { break }
            pid = process.parentPID
        }
        return chain
    }
}

public enum CodexObservationSample: Sendable {
    case success(Set<ObservedCodexAssertion>)
    case failure
}

/// Debounces positive/negative samples and expires stale state when system reads stop succeeding.
public struct CodexObservationReconciler: Sendable {
    private var active: [String: ObservedCodexAssertion] = [:]
    private var presentCounts: [String: Int] = [:]
    private var absentCounts: [String: Int] = [:]
    private var lastSuccessfulSampleAt: Date?

    public init() {}

    public mutating func consume(
        _ sample: CodexObservationSample,
        at now: Date,
    ) -> Set<ObservedCodexAssertion> {
        switch sample {
        case let .success(observed):
            lastSuccessfulSampleAt = now
            let observedByKey = Dictionary(observed.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

            for item in observed {
                absentCounts[item.key] = 0
                presentCounts[item.key, default: 0] += 1
                if presentCounts[item.key, default: 0] >= 2 {
                    active[item.key] = item
                }
            }

            let missingCandidates = Set(presentCounts.keys).subtracting(observedByKey.keys)
            for key in missingCandidates where active[key] == nil {
                presentCounts[key] = nil
            }
            for key in active.keys where observedByKey[key] == nil {
                presentCounts[key] = 0
                absentCounts[key, default: 0] += 1
                if absentCounts[key, default: 0] >= 2 {
                    active[key] = nil
                    absentCounts[key] = nil
                }
            }

        case .failure:
            if let lastSuccessfulSampleAt, now.timeIntervalSince(lastSuccessfulSampleAt) >= 10 {
                active.removeAll()
                presentCounts.removeAll()
                absentCounts.removeAll()
            }
        }
        return Set(active.values)
    }
}
