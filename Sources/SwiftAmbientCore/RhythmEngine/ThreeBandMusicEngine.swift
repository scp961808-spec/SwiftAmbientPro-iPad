import Foundation

public struct MusicBandsState: Equatable {
    public let levels: [Float]
    public let dominantGroup: Int
    public let slot: MusicEventSlot
    public let confidence: Double
    public let bpm: Double?
    public let pulseCount: Int64
    public let percussive: [Float]
    public let decisionReason: String

    public var dominantLabel: String {
        switch dominantGroup {
        case 0: return "Graves"
        case 1: return "Medios"
        case 2: return "Percusión aguda"
        default: return "Esperando ritmo"
        }
    }
}

public struct ThreeBandOutput: Equatable {
    public let color: Rgb
    public let brightness: Double
    public let state: MusicBandsState

    public var rgb: Rgb {
        color.scaled(brightness)
    }
}

/// Deterministic rhythm & color engine ported from Android `ThreeBandMusicEngine.kt`.
/// No random color jumps; bass always has priority when rhythmic evidence exists.
public final class ThreeBandMusicEngine {
    public let palette: SixColorMusicPalette
    private let lock = NSLock()
    private let rhythmicWeights: [Double]
    private let offInSilence: Bool
    private var floorBrightness: Double

    private var reference: [Double] = [0.008, 0.008, 0.008]
    private var previous: [Double] = [0, 0, 0]
    private var harmonic: [Double] = [0, 0, 0]
    private var fluxMean: [Double] = [0.03, 0.03, 0.03]
    private var fluxVariance: [Double] = [0.001, 0.001, 0.001]
    private var levels: [Double] = [0, 0, 0]
    private var percussive: [Double] = [0, 0, 0]
    private var lastHit: [Int64] = [-10_000, -10_000, -10_000]
    private var onsets: [[Int64]] = [[], [], []]

    private var generation: Int64 = .min
    private var firstFrameMs: Int64 = -1
    private var lastFrameMs: Int64 = -1
    private var lastBassMs: Int64 = -10_000
    private var silent = true
    private var owner = -1
    private var pulses: Int64 = 0
    private var pulseAtMs: Int64 = -10_000
    private var pulsePeak = 0.0
    private var pulseBase = 0.0
    private var attackMs = 25.0
    private var holdMs = 70.0
    private var decayMs = 180.0
    private var cadenceMs: Int64 = 100
    private var envelope = 0.0
    private var sustain = 0.0

    private var currentSlot: MusicEventSlot = .silenceRest
    private var currentDisplayColor: Rgb
    private var targetDisplayColor: Rgb
    private var lastColorStepMs: Int64 = -10_000
    private var saturationScale = 1.0
    private var observedBpm: Double?
    private var measuredBpm: Double?
    private var lastReason = "silence"

    public init(
        palette: SixColorMusicPalette = SixColorMusicPalette(),
        rhythmicWeights: [Double] = [1.5, 0.9, 1.05],
        floorBrightness: Double = 0.10,
        offInSilence: Bool = false
    ) {
        precondition(rhythmicWeights.count == 3)
        self.palette = palette
        self.rhythmicWeights = rhythmicWeights
        self.floorBrightness = max(0.0, min(0.5, floorBrightness))
        self.offInSilence = offInSilence
        self.currentDisplayColor = palette.silenceRest
        self.targetDisplayColor = palette.silenceRest
    }

    public func setFloorBrightness(_ value: Double) {
        lock.lock(); defer { lock.unlock() }
        floorBrightness = max(0.0, min(0.5, value))
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        resetLocked()
    }

    private func resetLocked() {
        reference = [0.008, 0.008, 0.008]
        previous = [0, 0, 0]
        harmonic = [0, 0, 0]
        fluxMean = [0.03, 0.03, 0.03]
        fluxVariance = [0.001, 0.001, 0.001]
        levels = [0, 0, 0]
        percussive = [0, 0, 0]
        lastHit = [-10_000, -10_000, -10_000]
        onsets = [[], [], []]
        generation = .min
        firstFrameMs = -1
        lastFrameMs = -1
        lastBassMs = -10_000
        silent = true
        owner = -1
        pulses = 0
        pulseAtMs = -10_000
        pulsePeak = 0
        pulseBase = 0
        envelope = 0
        sustain = 0
        currentSlot = .silenceRest
        currentDisplayColor = palette.silenceRest
        targetDisplayColor = palette.silenceRest
        lastColorStepMs = -10_000
        saturationScale = 1.0
        observedBpm = nil
        measuredBpm = nil
        lastReason = "reset"
    }

    public func observe(_ f: AudioFrameFeatures) {
        lock.lock(); defer { lock.unlock() }
        let now = f.timestampMs
        if generation != f.captureGeneration {
            resetLocked()
            generation = f.captureGeneration
        }
        if lastFrameMs >= 0 && now <= lastFrameMs { return }
        if firstFrameMs < 0 { firstFrameMs = now }
        let dt = lastFrameMs >= 0 ? max(0.001, min(0.25, Double(now - lastFrameMs) / 1000.0)) : 0.02
        lastFrameMs = now

        let energy = f.musicEnergy.count == 3 ? f.musicEnergy : [f.bass * 0.08, f.mid * 0.08, f.high * 0.08]
        let flux = f.musicFlux.count == 3 ? f.musicFlux : (0..<3).map { max(0.0, energy[$0] - previous[$0]) }
        let strongest = energy.filter { $0.isFinite }.max() ?? 0.0
        silent = strongest < 0.00065 || (f.rawRms > 0 && f.rawRms < 0.00035) || f.isSilent
        if let bpm = f.bpm, bpm.isFinite, (40.0...220.0).contains(bpm) {
            observedBpm = bpm
        }

        var strength = [0.0, 0.0, 0.0]
        var hits = [false, false, false]

        for i in 0..<3 {
            let e = energy[i].isFinite && energy[i] > 0 ? energy[i] : 0.0
            let rawFlux = flux[i].isFinite && flux[i] > 0 ? flux[i] : 0.0
            reference[i] = max(0.006, max(e, reference[i] * exp(-dt / 2.5)))
            let norm = silent ? 0.0 : max(0.0, min(1.0, e / reference[i]))
            levels[i] += (norm - levels[i]) * alpha(dt: dt, tau: 0.065)
            let transient = max(0.0, e - harmonic[i]) / reference[i]
            percussive[i] = max(0.0, min(1.0, transient))
            harmonic[i] += (e - harmonic[i]) * alpha(dt: dt, tau: 0.22)
            let rise = max(0.0, e - previous[i]) / reference[i]
            let novelty = max(0.0, min(2.0, 0.60 * rawFlux / reference[i] + 0.30 * rise + 0.10 * transient))
            let threshold = max(0.10, min(0.65, 0.075 + fluxMean[i] * 1.35 + sqrt(fluxVariance[i]) * 0.5))

            hits[i] = !silent
                && (now - firstFrameMs >= 100)
                && novelty > threshold
                && norm > 0.13
                && e >= strongest * 0.16
                && (now - lastHit[i] >= 155)

            if hits[i] {
                lastHit[i] = now
                onsets[i].append(now)
                if onsets[i].count > 12 { onsets[i].removeFirst() }
            }

            let conf = patternConfidence(group: i, now: now)
            if hits[i] {
                strength[i] = novelty * rhythmicWeights[i]
                    * sqrt(max(0.0, min(1.0, e / max(strongest, 1e-6))))
                    * (0.55 + 0.45 * conf)
            }
            let delta = novelty - fluxMean[i]
            fluxMean[i] += delta * alpha(dt: dt, tau: 0.65)
            fluxVariance[i] += (delta * delta - fluxVariance[i]) * alpha(dt: dt, tau: 0.80)
            previous[i] = e
        }

        if !silent && energy[0] > strongest * 0.22 && levels[0] > 0.18 {
            lastBassMs = now
        }

        var winner = 0
        for i in 1..<3 {
            if strength[i] > strength[winner] { winner = i }
        }
        guard strength[winner] > 0 else { return }

        if hits[0] && patternConfidence(group: 0, now: now) >= 0.30 && strength[0] >= strength[winner] * 0.40 {
            winner = 0
        }
        if winner != 0 && owner == 0 && patternConfidence(group: 0, now: now) >= 0.35 && (now - lastBassMs < 850) {
            return
        }
        if winner != 0 && (now - lastBassMs < 650) && patternConfidence(group: winner, now: now) < 0.70 {
            return
        }
        if owner >= 0 && winner != owner && winner != 0 && (now - lastHit[owner] < 550)
            && patternConfidence(group: owner, now: now) > 0.55
            && patternConfidence(group: winner, now: now) < 0.70 {
            return
        }

        owner = winner
        measuredBpm = patternBpm(group: winner) ?? observedBpm
        let bpm = measuredBpm ?? 100.0
        pulseBase = pulse(nowMs: now)
        pulseAtMs = now
        pulsePeak = max(pulseBase, max(0.0, min(1.0, 0.30 + 0.70 * (1.0 - exp(-strength[winner] * 1.8)))))
        attackMs = max(10.0, min(30.0, 30.0 - 15.0 * pulsePeak))
        holdMs = max(max(40.0, min(100.0, 60_000.0 / bpm * 0.12)), min(100.0, Double(cadenceMs)))
        decayMs = max(100.0, min(250.0, 60_000.0 / bpm * 0.32))
        pulses += 1

        if now - lastColorStepMs >= 220 {
            let (slot, slotColor) = palette.resolve(
                bass: Float(levels[0]),
                mid: Float(levels[1]),
                high: Float(levels[2]),
                beatOnset: winner == 0,
                isSilent: false
            )
            currentSlot = slot
            if slot == .bassKick && pulsePeak >= 0.72 {
                targetDisplayColor = palette.bassKick
                lastReason = "bass_kick_strong"
            } else if winner == 0 {
                targetDisplayColor = levels[0] >= 0.45 ? palette.bassKick : palette.bassSustain
                lastReason = levels[0] >= 0.45 ? "bass_priority_kick" : "bass_priority_sustain"
            } else {
                targetDisplayColor = slotColor
                lastReason = "slot_\(slot.rawValue)"
            }
            lastColorStepMs = now
        }
    }

    public func render(
        nowMs: Int64,
        dtSeconds: Double,
        maxBrightness: Double,
        controllerCadenceMs: Int64 = 100
    ) -> ThreeBandOutput {
        lock.lock(); defer { lock.unlock() }
        let dt = dtSeconds.isFinite ? max(0.0, min(0.25, dtSeconds)) : 0.0
        cadenceMs = max(50, min(350, controllerCadenceMs))
        let fresh = lastFrameMs >= 0 && (nowMs - lastFrameMs >= 0) && (nowMs - lastFrameMs <= 450)
        let active = fresh && !silent

        let satTarget = active ? (1.0 - 0.10 * levels[2]) : 1.0
        saturationScale += (satTarget - saturationScale) * alpha(dt: dt, tau: 0.35)

        let sustainTarget = (active && owner == 0 && (nowMs - lastBassMs < 220) && harmonic[0] > reference[0] * 0.20)
            ? levels[0] * 0.55
            : 0.0
        sustain += (sustainTarget - sustain) * alpha(dt: dt, tau: sustainTarget > sustain ? 0.10 : 0.18)

        envelope = active
            ? max(0.0, min(1.0, max(pulse(nowMs: nowMs), sustain)))
            : envelope * exp(-dt / 0.18)

        let cap = maxBrightness.isFinite ? max(0.0, min(1.0, maxBrightness)) : 0.8
        let floorLevel = (!active && offInSilence) ? 0.0 : min(floorBrightness, cap)
        let brightness = max(0.0, min(cap, floorLevel + (cap - floorLevel) * envelope))

        if !active {
            currentSlot = .silenceRest
            targetDisplayColor = palette.silenceRest
            lastReason = "silence_rest"
        }

        let lerpT = max(0.0, min(1.0, alpha(dt: dt, tau: active ? 0.14 : 0.45)))
        currentDisplayColor = ColorMath.lerpOklab(currentDisplayColor, targetDisplayColor, t: lerpT)
        let hsv = ColorMath.rgbToHsv(currentDisplayColor)
        let color = ColorMath.hsvToRgb(
            hueDeg: hsv.h,
            sat: max(0.0, min(1.0, hsv.s * saturationScale)),
            value: max(0.0, min(1.0, hsv.v))
        )

        let visibleLevels = fresh ? levels.map { Float($0) } : [0, 0, 0]
        let recentRhythm = owner >= 0 && fresh && (nowMs - lastHit[owner] >= 0) && (nowMs - lastHit[owner] <= 1500)
        let conf = recentRhythm ? patternConfidence(group: owner, now: nowMs) : 0.0
        let domGroup = (pulses > 0 && (recentRhythm || (active && owner == 0 && sustain > 0.1))) ? owner : -1
        let state = MusicBandsState(
            levels: visibleLevels,
            dominantGroup: domGroup,
            slot: currentSlot,
            confidence: conf,
            bpm: (recentRhythm || active) ? (measuredBpm ?? observedBpm) : nil,
            pulseCount: pulses,
            percussive: fresh ? percussive.map { Float($0) } : [0, 0, 0],
            decisionReason: lastReason
        )
        return ThreeBandOutput(color: color, brightness: brightness, state: state)
    }

    private func pulse(nowMs: Int64) -> Double {
        let age = Double(nowMs - pulseAtMs)
        if age < 0 || pulsePeak <= 0 { return 0 }
        if age < attackMs {
            return pulseBase + (pulsePeak - pulseBase) * ColorMath.smoothstep(age / attackMs)
        } else if age < attackMs + holdMs {
            return pulsePeak
        } else {
            return pulsePeak * exp(-(age - attackMs - holdMs) / decayMs)
        }
    }

    private func patternConfidence(group: Int, now: Int64) -> Double {
        let times = onsets[group]
        guard times.count >= 2, let last = times.last, (now - last) <= 2500 else { return 0 }
        var intervals: [Double] = []
        for i in 1..<times.count {
            intervals.append(Double(times[i] - times[i - 1]))
        }
        let tail = Array(intervals.suffix(7))
        let mean = max(1.0, tail.reduce(0, +) / Double(tail.count))
        let deviation = tail.reduce(0) { $0 + abs($1 - mean) } / (Double(tail.count) * mean)
        var repeatingPairs = 0.0
        if tail.count >= 4 {
            var matches = 0
            for i in 2..<tail.count {
                if abs(tail[i] - tail[i - 2]) < mean * 0.18 { matches += 1 }
            }
            repeatingPairs = Double(matches) / Double(tail.count - 2)
        }
        let regularity = max(exp(-deviation * 4.0), repeatingPairs * 0.9)
        let evidence = max(0.0, min(1.0, Double(tail.count) / 3.0))
        return max(0.0, min(1.0, regularity * evidence * exp(-max(0.0, Double(now - last - 1000)) / 2000.0)))
    }

    private func patternBpm(group: Int) -> Double? {
        let times = onsets[group]
        guard times.count >= 4 else { return nil }
        var intervals: [Int64] = []
        for i in 1..<times.count {
            let d = times[i] - times[i - 1]
            if d >= 260 && d <= 1500 { intervals.append(d) }
        }
        let tail = Array(intervals.suffix(5)).sorted()
        guard tail.count >= 3 else { return nil }
        var bpm = 60_000.0 / Double(tail[tail.count / 2])
        if bpm < 48.0 { bpm *= 2.0 }
        if bpm > 200.0 { bpm *= 0.5 }
        if let obs = observedBpm, abs(obs - bpm) < 12.0 { return obs }
        return bpm
    }

    private func alpha(dt: Double, tau: Double) -> Double {
        1.0 - exp(-dt / tau)
    }
}
