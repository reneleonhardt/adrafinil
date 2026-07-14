import AdrafinilShared
import Foundation
import OSLog

/// Independently reconciles Codex's live macOS power assertions. It never treats a read failure,
/// process-name match, or hook edge by itself as proof that Codex is working.
@MainActor
final class CodexAssertionObserver {
    var hookPIDSource: (() async -> Set<pid_t>)?
    var onActiveChange: ((Set<ObservedCodexAssertion>) -> Void)?
    var onStatusChange: ((CodexLidExtensionStatus) -> Void)?
    private(set) var status: CodexLidExtensionStatus = .idle

    private let log = Logger(subsystem: AdrafinilConstants.daemonBundleID, category: "CodexObserver")
    private var timer: Timer?
    private var reconciler = CodexObservationReconciler()
    private var lastReported: Set<ObservedCodexAssertion> = []
    private var latestObserved: Set<ObservedCodexAssertion> = []
    private var suppressedKeys: Set<String> = []
    private var suppressNextSuccessfulSnapshot = false
    private var sampleWatchdog = CodexObservationSampleWatchdog()
    private var sampleTimeoutTask: Task<Void, Never>?
    private var generation: UInt = 0
    private var readFailed = false

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { @MainActor in await sample() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        generation &+= 1
        reconciler = CodexObservationReconciler()
        latestObserved = []
        suppressedKeys = []
        suppressNextSuccessfulSnapshot = false
        setStatus(.idle)
        if !lastReported.isEmpty {
            lastReported = []
            onActiveChange?([])
        }
    }

    /// Clears the current extension and suppresses the same live kernel assertions until they
    /// disappear. This makes an explicit force-release durable for the current turn without
    /// disabling observation for the next one.
    func forceRelease() {
        generation &+= 1
        suppressedKeys.formUnion(latestObserved.map(\.key))
        suppressedKeys.formUnion(lastReported.map(\.key))
        suppressNextSuccessfulSnapshot = true
        reconciler = CodexObservationReconciler()
        if !lastReported.isEmpty {
            lastReported = []
            onActiveChange?([])
        }
    }

    private func sample() async {
        guard timer != nil, let sampleToken = sampleWatchdog.begin() else { return }
        let sampleGeneration = generation
        sampleTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            self?.sampleTimedOut(token: sampleToken, generation: sampleGeneration)
        }
        let hookPIDs = await hookPIDSource?() ?? []
        let read = await Task.detached(priority: .utility) {
            guard case let .success(assertions) = PowerAssertionReader.records(),
                  let processes = ProcessResolver.processSnapshot() else {
                return (CodexObservationSample.failure, false)
            }
            let supportedDesktopOwnerPIDs = Self.supportedDesktopOwnerPIDs(
                assertions: assertions,
                processes: processes,
            )
            let observed = CodexAssertionClassifier.classify(
                assertions: assertions,
                processes: processes,
                hookPIDs: hookPIDs,
                supportedDesktopOwnerPIDs: supportedDesktopOwnerPIDs,
            )
            return (
                CodexObservationSample.success(observed),
                CodexAssertionClassifier.hasUnsupportedDesktopFingerprint(
                    assertions: assertions,
                    processes: processes,
                    supportedDesktopOwnerPIDs: supportedDesktopOwnerPIDs,
                ),
            )
        }.value

        let resultIsEligible = sampleWatchdog.complete(sampleToken)
        sampleTimeoutTask?.cancel()
        sampleTimeoutTask = nil
        guard resultIsEligible, generation == sampleGeneration, timer != nil else { return }
        let eligibleSample: CodexObservationSample
        switch read.0 {
        case let .success(observed):
            readFailed = false
            latestObserved = observed
            if suppressNextSuccessfulSnapshot {
                suppressedKeys.formUnion(observed.map(\.key))
                suppressNextSuccessfulSnapshot = false
            }
            suppressedKeys.formIntersection(observed.map(\.key))
            eligibleSample = .success(Set(observed.filter { !suppressedKeys.contains($0.key) }))
        case .failure:
            eligibleSample = .failure
        }
        let active = reconciler.consume(eligibleSample, at: Date())
        if !active.isEmpty {
            setStatus(.armed)
        } else {
            switch eligibleSample {
            case let .success(eligible):
                if !eligible.isEmpty {
                    setStatus(.arming)
                } else {
                    setStatus(read.1 ? .unsupported : .idle)
                }
            case .failure:
                if status == .armed || status == .arming {
                    setStatus(.idle)
                }
            }
        }
        guard active != lastReported else { return }
        lastReported = active
        onActiveChange?(active)
    }

    private func sampleTimedOut(token: UInt, generation sampleGeneration: UInt) {
        guard generation == sampleGeneration, sampleWatchdog.markTimedOut(token) else { return }
        generation &+= 1
        reconciler = CodexObservationReconciler()
        latestObserved = []
        if !readFailed {
            readFailed = true
            log.error("Power-assertion observation timed out; failing closed")
        }
        if !lastReported.isEmpty {
            lastReported = []
            onActiveChange?([])
        }
        setStatus(.idle)
    }

    private func setStatus(_ newStatus: CodexLidExtensionStatus) {
        guard newStatus != status else { return }
        status = newStatus
        onStatusChange?(newStatus)
    }

    /// The aggregate Desktop assertion is undocumented, so enable it only for the exact app build
    /// whose active/idle behavior was verified. A future update falls back to task hooks until its
    /// signal is tested and added deliberately.
    private nonisolated static func supportedDesktopOwnerPIDs(
        assertions: [PowerAssertionRecord],
        processes: [ProcessSnapshot],
    ) -> Set<pid_t> {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = Set(assertions.compactMap { assertion -> pid_t? in
            guard assertion.type == "NoIdleSleepAssertion", assertion.name == "Electron" else { return nil }
            return assertion.ownerPID
        })
        return Set(candidates.compactMap { pid in
            guard let process = byPID[pid],
                  let bundleURL = desktopBundleURL(forExecutablePath: process.executablePath),
                  let bundle = Bundle(url: bundleURL),
                  let bundleIdentifier = bundle.bundleIdentifier,
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  CodexAssertionClassifier.isSupportedDesktopBuild(
                      bundleIdentifier: bundleIdentifier,
                      version: version,
                      build: build,
                  ) else { return nil }
            return pid
        })
    }

    private nonisolated static func desktopBundleURL(forExecutablePath path: String) -> URL? {
        let lowercased = path.lowercased()
        guard lowercased.hasSuffix("/chatgpt.app/contents/macos/chatgpt") else { return nil }
        let range = (lowercased as NSString).range(of: ".app/contents/macos/", options: .backwards)
        guard range.location != NSNotFound else { return nil }
        let appPath = (path as NSString).substring(to: range.location + ".app".count)
        return URL(fileURLWithPath: appPath, isDirectory: true)
    }
}
