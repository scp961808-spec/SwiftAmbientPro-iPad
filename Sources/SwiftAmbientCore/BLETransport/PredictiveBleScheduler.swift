import Foundation

/// Strict cadence & session-health scheduler for LEDBLE controllers.
/// Fixes the Android 2.5.2 bug where 1 single write timeout immediately tore down the GATT session.
public final class PredictiveBleScheduler {
    private let lock = NSLock()
    private var lastWriteCompletedMs: Int64 = -1
    private var nextAllowedWriteMs: Int64 = 0
    private var currentCadenceMs: Int64
    private let minWriteGapMs: Int64
    private let maxCadenceMs: Int64
    private var consecutiveFailures: Int = 0
    private var lastGattLatencyMs: Int64 = 0
    private var latencySamples: [Double] = []

    public init(minWriteGapMs: Int64 = 50, defaultCadenceMs: Int64 = 100, maxCadenceMs: Int64 = 350) {
        self.minWriteGapMs = max(50, minWriteGapMs)
        self.currentCadenceMs = max(self.minWriteGapMs, defaultCadenceMs)
        self.maxCadenceMs = max(self.currentCadenceMs, maxCadenceMs)
    }

    public var adaptiveCadenceMs: Int64 {
        lock.lock(); defer { lock.unlock() }
        return currentCadenceMs
    }

    public func canWriteNow(nowMs: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return nowMs >= nextAllowedWriteMs
    }

    public func recordWriteSuccess(nowMs: Int64, latencyMs: Int64) {
        lock.lock(); defer { lock.unlock() }
        lastWriteCompletedMs = nowMs
        lastGattLatencyMs = max(0, latencyMs)
        latencySamples.append(Double(lastGattLatencyMs))
        if latencySamples.count > 200 { latencySamples.removeFirst() }
        consecutiveFailures = 0
        // Gradually recover cadence toward 100ms when peripheral stays healthy
        if currentCadenceMs > 100 {
            currentCadenceMs = max(100, currentCadenceMs - 10)
        }
        nextAllowedWriteMs = nowMs + max(minWriteGapMs, currentCadenceMs)
    }

    /// Returns `true` if the session should be isolated/recovered.
    /// Isolated 1–2 timeouts slow cadence progressively instead of tearing down BLE.
    public func recordWriteFailure(nowMs: Int64, isTimeout: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        consecutiveFailures += 1
        currentCadenceMs = min(maxCadenceMs, currentCadenceMs + 40)
        nextAllowedWriteMs = nowMs + currentCadenceMs
        if isTimeout {
            // Isolate only on repeated ambiguous timeouts (or severe streak)
            return consecutiveFailures >= 3
        }
        return consecutiveFailures >= 5
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        lastWriteCompletedMs = -1
        nextAllowedWriteMs = 0
        consecutiveFailures = 0
        currentCadenceMs = max(minWriteGapMs, 100)
    }

    public func latencyPercentilesMs() -> (p50: Double, p95: Double, p99: Double, count: Int) {
        lock.lock(); defer { lock.unlock() }
        let sorted = latencySamples.sorted()
        guard !sorted.isEmpty else { return (0, 0, 0, 0) }
        func pct(_ p: Double) -> Double {
            let idx = Int((Double(sorted.count - 1) * p).rounded())
            return sorted[max(0, min(sorted.count - 1, idx))]
        }
        return (pct(0.50), pct(0.95), pct(0.99), sorted.count)
    }
}
