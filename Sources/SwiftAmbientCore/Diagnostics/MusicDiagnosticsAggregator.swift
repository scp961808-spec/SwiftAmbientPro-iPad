import Foundation

public struct MusicDiagnosticsSummary: Codable, Equatable {
    public let windowDurationSeconds: Double
    public let framesAnalyzed: Int64
    public let framesDropped: Int64
    public let avgBass: Double
    public let avgLowMid: Double
    public let avgMid: Double
    public let avgHigh: Double
    public let avgNoiseFloor: Double
    public let avgDspLatencyMs: Double
    public let avgBpm: Double?
    public let avgBpmConfidence: Double
    public let transientsDetected: Int64
    public let bassKicksDetected: Int64
    public let colorChanges: Int64
    public let lastColorHex: String
    public let lastChangeReason: String
}

/// Aggregates numeric musical telemetry efficiently without storing raw PCM or audio.
public final class MusicDiagnosticsAggregator {
    private let lock = NSLock()
    private var windowStartSeconds: Double = 0
    private var frames: Int64 = 0
    private var dropped: Int64 = 0
    private var sumBass = 0.0
    private var sumLowMid = 0.0
    private var sumMid = 0.0
    private var sumHigh = 0.0
    private var sumNoise = 0.0
    private var sumDspLatency = 0.0
    private var sumBpm = 0.0
    private var bpmCount: Int64 = 0
    private var sumConf = 0.0
    private var transients: Int64 = 0
    private var bassKicks: Int64 = 0
    private var colorChanges: Int64 = 0
    private var lastColorHex = "#FF0000"
    private var lastReason = "silence"

    public init(startSeconds: Double = ProcessInfo.processInfo.systemUptime) {
        self.windowStartSeconds = startSeconds
    }

    public func recordFrame(_ f: AudioFrameFeatures) {
        lock.lock(); defer { lock.unlock() }
        frames += 1
        sumBass += f.bass
        sumLowMid += f.lowMid
        sumMid += f.mid
        sumHigh += f.high
        sumNoise += f.noiseFloor
        sumDspLatency += f.processingLatencyMs
        if let bpm = f.bpm, bpm.isFinite {
            sumBpm += bpm
            bpmCount += 1
        }
        sumConf += f.bpmConfidence
        if f.onsetStrength > 0.35 && !f.isSilent {
            transients += 1
        }
    }

    public func recordDroppedFrame() {
        lock.lock(); defer { lock.unlock() }
        dropped += 1
    }

    public func recordDecision(slot: MusicEventSlot, color: Rgb, reason: String) {
        lock.lock(); defer { lock.unlock() }
        let hex = color.hexString
        if hex != lastColorHex || reason != lastReason {
            colorChanges += 1
            lastColorHex = hex
            lastReason = reason
        }
        if slot == .bassKick {
            bassKicks += 1
        }
    }

    public func drainIfReady(nowSeconds: Double, intervalSeconds: Double) -> MusicDiagnosticsSummary? {
        lock.lock(); defer { lock.unlock() }
        let elapsed = nowSeconds - windowStartSeconds
        guard elapsed >= intervalSeconds, (frames > 0 || dropped > 0) else { return nil }
        let n = max(1.0, Double(frames))
        let summary = MusicDiagnosticsSummary(
            windowDurationSeconds: elapsed,
            framesAnalyzed: frames,
            framesDropped: dropped,
            avgBass: sumBass / n,
            avgLowMid: sumLowMid / n,
            avgMid: sumMid / n,
            avgHigh: sumHigh / n,
            avgNoiseFloor: sumNoise / n,
            avgDspLatencyMs: sumDspLatency / n,
            avgBpm: bpmCount > 0 ? (sumBpm / Double(bpmCount)) : nil,
            avgBpmConfidence: sumConf / n,
            transientsDetected: transients,
            bassKicksDetected: bassKicks,
            colorChanges: colorChanges,
            lastColorHex: lastColorHex,
            lastChangeReason: lastReason
        )
        windowStartSeconds = nowSeconds
        frames = 0; dropped = 0
        sumBass = 0; sumLowMid = 0; sumMid = 0; sumHigh = 0
        sumNoise = 0; sumDspLatency = 0; sumBpm = 0; bpmCount = 0; sumConf = 0
        transients = 0; bassKicks = 0; colorChanges = 0
        return summary
    }
}
