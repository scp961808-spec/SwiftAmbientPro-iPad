import Foundation

/// Bounded priority command queue with strictly separated counters for v1.0.1.
/// Never counts write-without-response as GATT confirmation.
public final class BleCommandQueue {
    public let maxControlDepth: Int
    private let lock = NSLock()
    private var controlQueue: [BleCommand] = []
    private var latestRgb: BleCommand?
    private var lastDispatchedRgbBytes: [UInt8]?
    public private(set) var telemetry = BleTelemetryCounters()

    public init(maxControlDepth: Int = 16) {
        self.maxControlDepth = max(4, maxControlDepth)
    }

    public var depth: Int {
        lock.lock(); defer { lock.unlock() }
        return controlQueue.count + (latestRgb == nil ? 0 : 1)
    }

    public func enqueue(_ command: BleCommand, currentGeneration: Int64) {
        lock.lock(); defer { lock.unlock() }
        telemetry.generated += 1

        guard command.generation == currentGeneration else {
            telemetry.droppedStale += 1
            return
        }

        if command.kind.isControlCommand {
            if command.kind == .power {
                if latestRgb != nil {
                    telemetry.droppedStale += 1
                    latestRgb = nil
                }
                lastDispatchedRgbBytes = nil
            }
            if controlQueue.count >= maxControlDepth {
                controlQueue.removeFirst()
                telemetry.droppedOverflow += 1
            }
            controlQueue.append(command)
            controlQueue.sort {
                if $0.kind.priority != $1.kind.priority { return $0.kind.priority > $1.kind.priority }
                return $0.id < $1.id
            }
            telemetry.queued += 1
        } else {
            if let last = lastDispatchedRgbBytes, last == command.bytes, latestRgb == nil {
                telemetry.deduped += 1
                return
            }
            if let existing = latestRgb, existing.bytes == command.bytes {
                telemetry.deduped += 1
                return
            }
            if latestRgb != nil {
                telemetry.droppedStale += 1
            }
            latestRgb = command
            telemetry.queued += 1
        }
    }

    public func dequeueNext(nowMs: Int64, currentGeneration: Int64) -> BleCommand? {
        lock.lock(); defer { lock.unlock() }
        pruneLocked(nowMs: nowMs, currentGeneration: currentGeneration)
        if !controlQueue.isEmpty {
            return controlQueue.removeFirst()
        }
        if let rgb = latestRgb {
            latestRgb = nil
            lastDispatchedRgbBytes = rgb.bytes
            return rgb
        }
        return nil
    }

    public func clearAll() {
        lock.lock(); defer { lock.unlock() }
        controlQueue.removeAll()
        latestRgb = nil
        lastDispatchedRgbBytes = nil
    }

    public func recordSent(hex: String, withResponse: Bool) {
        lock.lock(); defer { lock.unlock() }
        telemetry.sent += 1
        telemetry.acceptedByCoreBluetooth += 1
        if !withResponse {
            telemetry.writesWithoutResponse += 1
        }
        telemetry.lastHex = hex
    }

    public func recordGattConfirmed() {
        lock.lock(); defer { lock.unlock() }
        telemetry.confirmedByGatt += 1
    }

    public func recordFailed() {
        lock.lock(); defer { lock.unlock() }
        telemetry.failed += 1
    }

    public func recordTimeout() {
        lock.lock(); defer { lock.unlock() }
        telemetry.timeouts += 1
    }

    public func recordStaleCallbackIgnored() {
        lock.lock(); defer { lock.unlock() }
        telemetry.staleCallbacksIgnored += 1
    }

    public func recordAmbiguousSessionIsolation() {
        lock.lock(); defer { lock.unlock() }
        telemetry.ambiguousSessionIsolations += 1
    }

    public func recordManualPhysicalConfirmation(note: String) {
        lock.lock(); defer { lock.unlock() }
        telemetry.manualPhysicalConfirmations += 1
        telemetry.lastPhysicalObservationNote = note
    }

    public func snapshotTelemetry() -> BleTelemetryCounters {
        lock.lock(); defer { lock.unlock() }
        return telemetry
    }

    private func pruneLocked(nowMs: Int64, currentGeneration: Int64) {
        let before = controlQueue.count
        controlQueue.removeAll { cmd in
            cmd.generation != currentGeneration || (nowMs - cmd.createdAtMs) > cmd.maxAgeMs
        }
        telemetry.droppedStale += Int64(before - controlQueue.count)
        if let rgb = latestRgb {
            if rgb.generation != currentGeneration || (nowMs - rgb.createdAtMs) > rgb.maxAgeMs {
                latestRgb = nil
                telemetry.droppedStale += 1
            }
        }
    }
}
