import Foundation

/// Finite discovery/recovery policy ported from Android `ReconnectPolicy.kt`.
/// Respects manual disconnect/power-off and avoids aggressive infinite scanning.
public final class ReconnectPolicy {
    public let maximumFailures: Int
    public let sessionLimitMs: Int64
    public let stableConnectionMs: Int64
    public let baseBackoffMs: Int64
    public let maxBackoffMs: Int64

    private let lock = NSLock()
    private var startedMs: Int64 = -1
    private var readySinceMs: Int64 = -1
    private var failures: Int = 0
    private var paused: Bool = true
    private var manualDisconnect: Bool = false

    public init(
        maximumFailures: Int = 5,
        sessionLimitMs: Int64 = 90_000,
        stableConnectionMs: Int64 = 30_000,
        baseBackoffMs: Int64 = 1_000,
        maxBackoffMs: Int64 = 10_000
    ) {
        self.maximumFailures = max(1, maximumFailures)
        self.sessionLimitMs = max(1_000, sessionLimitMs)
        self.stableConnectionMs = max(1_000, stableConnectionMs)
        self.baseBackoffMs = max(250, baseBackoffMs)
        self.maxBackoffMs = max(self.baseBackoffMs, maxBackoffMs)
    }

    public func begin(nowMs: Int64) {
        lock.lock(); defer { lock.unlock() }
        startedMs = nowMs
        readySinceMs = -1
        failures = 0
        paused = false
        manualDisconnect = false
    }

    public func onReady(nowMs: Int64) {
        lock.lock(); defer { lock.unlock() }
        readySinceMs = nowMs
    }

    public func pauseByUser() {
        lock.lock(); defer { lock.unlock() }
        paused = true
        manualDisconnect = true
        readySinceMs = -1
    }

    public func pause() {
        lock.lock(); defer { lock.unlock() }
        paused = true
        readySinceMs = -1
    }

    public func afterFailure(nowMs: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !paused, !manualDisconnect else { return false }
        if readySinceMs >= 0 && (nowMs - readySinceMs) >= stableConnectionMs {
            startedMs = nowMs
            failures = 0
        }
        readySinceMs = -1
        failures += 1
        if failures >= maximumFailures || (startedMs >= 0 && (nowMs - startedMs) >= sessionLimitMs) {
            paused = true
        }
        return !paused
    }

    /// Bounded exponential backoff sequence: 1 s, 2 s, 4 s, 8 s, max 10 s (for default base=1s, max=10s).
    public func nextBackoffMs() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let shift = max(0, min(failures - 1, 4))
        let expFactor = Int64(1 << shift)
        return min(maxBackoffMs, baseBackoffMs * expFactor)
    }

    public func canAttempt(nowMs: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !manualDisconnect else { return false }
        if !paused && startedMs >= 0 && (nowMs - startedMs) >= sessionLimitMs {
            paused = true
        }
        return !paused
    }

    public var failureCount: Int {
        lock.lock(); defer { lock.unlock() }
        return failures
    }

    public var isManualDisconnect: Bool {
        lock.lock(); defer { lock.unlock() }
        return manualDisconnect
    }
}
