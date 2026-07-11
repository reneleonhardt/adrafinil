import AdrafinilShared
import Foundation

/// Independently reconciles Codex's live macOS power assertions. It never treats a read failure,
/// process-name match, or hook edge by itself as proof that Codex is working.
@MainActor
final class CodexAssertionObserver {
    var hookPIDSource: (() async -> Set<pid_t>)?
    var onActiveChange: ((Set<ObservedCodexAssertion>) -> Void)?

    private var timer: Timer?
    private var reconciler = CodexObservationReconciler()
    private var lastReported: Set<ObservedCodexAssertion> = []
    private var latestObserved: Set<ObservedCodexAssertion> = []
    private var suppressedKeys: Set<String> = []
    private var suppressNextSuccessfulSnapshot = false
    private var isSampling = false
    private var generation: UInt = 0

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
        isSampling = false
        reconciler = CodexObservationReconciler()
        latestObserved = []
        suppressedKeys = []
        suppressNextSuccessfulSnapshot = false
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
        isSampling = false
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
        guard timer != nil, !isSampling else { return }
        isSampling = true
        let sampleGeneration = generation
        defer {
            if generation == sampleGeneration { isSampling = false }
        }
        let hookPIDs = await hookPIDSource?() ?? []
        let sample = await Task.detached(priority: .utility) {
            guard case let .success(assertions) = PowerAssertionReader.records(),
                  let processes = ProcessResolver.processSnapshot() else {
                return CodexObservationSample.failure
            }
            return CodexObservationSample.success(CodexAssertionClassifier.classify(
                assertions: assertions,
                processes: processes,
                hookPIDs: hookPIDs,
            ))
        }.value

        guard generation == sampleGeneration, timer != nil else { return }
        let eligibleSample: CodexObservationSample
        switch sample {
        case let .success(observed):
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
        guard active != lastReported else { return }
        lastReported = active
        onActiveChange?(active)
    }
}
