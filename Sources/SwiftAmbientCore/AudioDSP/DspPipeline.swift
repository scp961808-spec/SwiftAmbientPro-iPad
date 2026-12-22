import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// Reusable-buffer, microphone-only DSP pipeline.
/// Uses Accelerate/vDSP on iPadOS/macOS with a pure-Swift radix-2 FFT fallback for non-Apple unit tests.
/// Never stores, logs, or exports raw PCM audio.
public final class DspPipeline {
    public let fftSize: Int
    public private(set) var sampleRate: Double
    public private(set) var highPassEnabled: Bool
    public private(set) var inputGain: Double
    public private(set) var noiseGateMultiplier: Double

    private var window: [Float]
    private var windowedBuffer: [Float]
    private var magnitudes: [Float]
    private var prevMagnitudes: [Float]
    private var prevBandEnergy: [Double] = [0, 0, 0]

    // 1st-order high-pass filter (~75 Hz cutoff for engine/road rumble)
    private var hpPrevX: Float = 0
    private var hpPrevY: Float = 0
    private var hpAlpha: Float = 0.99

    // Adaptive state
    private var agcPeak: Double = 0.08
    private var noiseFloor: Double = 0.0025
    private var smoothBass: Double = 0
    private var smoothLowMid: Double = 0
    private var smoothMid: Double = 0
    private var smoothHigh: Double = 0
    private var smoothRms: Double = 0

    // Rolling onset envelope for autocorrelation BPM (~10 s window)
    private let envCapacity = 512
    private var onsetHistory: [Double]
    private var timeHistoryMs: [Int64]
    private var envHead = 0
    private var envCount = 0
    private var frameCounter = 0
    private var lastBpmEstimate: Double?
    private var lastBpmConfidence: Double = 0

    #if canImport(Accelerate)
    private var fftSetup: FFTSetup?
    private let log2n: vDSP_Length
    private var realPart: [Float]
    private var imagPart: [Float]
    #else
    private var realPart: [Double]
    private var imagPart: [Double]
    #endif

    public init(
        sampleRate: Double = 44_100,
        fftSize: Int = 1024,
        highPassForCarMic: Bool = true,
        inputGain: Double = 1.0,
        noiseGateMultiplier: Double = 1.45
    ) {
        let validSize = (fftSize == 2048) ? 2048 : 1024
        self.fftSize = validSize
        self.sampleRate = max(8_000, sampleRate)
        self.highPassEnabled = highPassForCarMic
        self.inputGain = max(0.25, min(4.0, inputGain))
        self.noiseGateMultiplier = max(1.0, min(4.0, noiseGateMultiplier))

        self.window = [Float](repeating: 0, count: validSize)
        self.windowedBuffer = [Float](repeating: 0, count: validSize)
        self.magnitudes = [Float](repeating: 0, count: validSize / 2)
        self.prevMagnitudes = [Float](repeating: 0, count: validSize / 2)
        self.onsetHistory = [Double](repeating: 0, count: envCapacity)
        self.timeHistoryMs = [Int64](repeating: 0, count: envCapacity)

        for i in 0..<validSize {
            window[i] = 0.5 * (1.0 - cos(2.0 * Float.pi * Float(i) / Float(validSize - 1)))
        }

        #if canImport(Accelerate)
        self.log2n = vDSP_Length(log2(Double(validSize)))
        self.fftSetup = vDSP_create_fftsetup(self.log2n, FFTRadix(kFFTRadix2))
        self.realPart = [Float](repeating: 0, count: validSize / 2)
        self.imagPart = [Float](repeating: 0, count: validSize / 2)
        #else
        self.realPart = [Double](repeating: 0, count: validSize)
        self.imagPart = [Double](repeating: 0, count: validSize)
        #endif

        updateHpAlpha()
    }

    deinit {
        #if canImport(Accelerate)
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
        #endif
    }

    public func configure(
        sampleRate: Double? = nil,
        highPassForCarMic: Bool? = nil,
        inputGain: Double? = nil,
        noiseGateMultiplier: Double? = nil
    ) {
        var resetNeeded = false
        if let sr = sampleRate {
            let clamped = max(8_000, sr)
            if abs(clamped - self.sampleRate) > 1.0 {
                self.sampleRate = clamped
                resetNeeded = true
            }
        }
        if let hp = highPassForCarMic, hp != self.highPassEnabled {
            self.highPassEnabled = hp
            resetNeeded = true
        }
        if let gain = inputGain {
            self.inputGain = max(0.25, min(4.0, gain))
        }
        if let gate = noiseGateMultiplier {
            self.noiseGateMultiplier = max(1.0, min(4.0, gate))
        }
        updateHpAlpha()
        if resetNeeded { resetAnalysis() }
    }

    public func resetAnalysis() {
        prevMagnitudes.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        magnitudes.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        prevBandEnergy = [0, 0, 0]
        hpPrevX = 0
        hpPrevY = 0
        agcPeak = 0.08
        noiseFloor = 0.0025
        smoothBass = 0
        smoothLowMid = 0
        smoothMid = 0
        smoothHigh = 0
        smoothRms = 0
        onsetHistory.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        timeHistoryMs.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        envHead = 0
        envCount = 0
        frameCounter = 0
        lastBpmEstimate = nil
        lastBpmConfidence = 0
    }

    private func updateHpAlpha() {
        let cutoff = 75.0 // Suppress engine & road rumble in cabin mic
        let rc = 1.0 / (2.0 * Double.pi * cutoff)
        let dt = 1.0 / sampleRate
        hpAlpha = Float(max(0.5, min(0.999, rc / (rc + dt))))
    }

    /// Processes normalized float PCM samples (`[-1.0, 1.0]`). Never retains the buffer.
    public func process(
        samples: [Float],
        count: Int? = nil,
        timestampMs: Int64,
        captureGeneration: Int64 = 0
    ) -> AudioFrameFeatures {
        let t0 = ProcessInfo.processInfo.systemUptime
        let n = min(count ?? samples.count, fftSize)
        guard n > 0 else {
            return AudioFrameFeatures(sampleRateHz: Int(sampleRate), timestampMs: timestampMs, captureGeneration: captureGeneration)
        }

        let gain = Float(inputGain)
        let useHp = highPassEnabled
        let alpha = hpAlpha
        var px = hpPrevX
        var py = hpPrevY
        var sumSq: Double = 0
        var clippedCount = 0

        for i in 0..<fftSize {
            let raw = i < n ? (samples[i] * gain) : 0
            if i < n && abs(raw) >= 0.97 { clippedCount += 1 }
            let filtered: Float
            if useHp && i < n {
                let y = alpha * (py + raw - px)
                px = raw
                py = y
                filtered = y
            } else {
                filtered = raw
            }
            if i < n {
                let d = Double(filtered)
                sumSq += d * d
            }
            windowedBuffer[i] = filtered * window[i]
        }
        hpPrevX = px
        hpPrevY = py

        let rmsRaw = sqrt(sumSq / Double(n))
        let clipping = clippedCount > max(2, n / 100)

        // Adaptive noise floor (faster drop, very slow rise to ignore steady cabin hum)
        if useHp {
            if rmsRaw < noiseFloor {
                noiseFloor = noiseFloor * 0.94 + rmsRaw * 0.06
            } else {
                noiseFloor = min(0.030, noiseFloor * 0.998 + rmsRaw * 0.002)
            }
        } else {
            noiseFloor = 0.0025
        }
        let silenceThreshold = max(0.0045, noiseFloor * noiseGateMultiplier)
        let isSilent = rmsRaw < silenceThreshold
        let rmsDb = rmsRaw > 1e-6 ? max(-96.0, 20.0 * log10(rmsRaw)) : -96.0

        agcPeak = max(0.04, max(rmsRaw, agcPeak * 0.996))
        let rmsNorm = max(0.0, min(1.0, max(0.0, rmsRaw - (useHp ? noiseFloor * 0.5 : 0.0)) / agcPeak))
        smoothRms = smoothRms * 0.72 + rmsNorm * 0.28

        computeFftMagnitudes()

        let half = fftSize / 2
        let binHz = sampleRate / Double(fftSize)

        var bassSum = 0.0; var bassN = 0
        var lowMidSum = 0.0; var lowMidN = 0
        var midSum = 0.0; var midN = 0
        var highSum = 0.0; var highN = 0
        var weightedFreq = 0.0; var totalMag = 0.0
        var totalFlux = 0.0
        var fluxBands: [Double] = [0, 0, 0]

        for i in 1..<half {
            let m = Double(magnitudes[i])
            let prev = Double(prevMagnitudes[i])
            let diff = m - prev
            if diff > 0 { totalFlux += diff }
            prevMagnitudes[i] = Float(m)

            let f = Double(i) * binHz
            weightedFreq += f * m
            totalMag += m

            if f < 160.0 {
                bassSum += m; bassN += 1
                if diff > 0 { fluxBands[0] += diff }
            } else if f < 450.0 {
                lowMidSum += m; lowMidN += 1
                midSum += m; midN += 1
                if diff > 0 { fluxBands[1] += diff }
            } else if f < 2200.0 {
                midSum += m; midN += 1
                if diff > 0 { fluxBands[1] += diff }
            } else {
                highSum += m; highN += 1
                if diff > 0 { fluxBands[2] += diff }
            }
        }

        let scale = 1.0 / max(0.01, agcPeak * 0.45)
        let bassRaw = bassN > 0 ? max(0.0, min(1.0, (bassSum / Double(bassN)) * scale)) : 0
        let lowMidRaw = lowMidN > 0 ? max(0.0, min(1.0, (lowMidSum / Double(lowMidN)) * scale)) : 0
        let midRaw = midN > 0 ? max(0.0, min(1.0, (midSum / Double(midN)) * scale)) : 0
        let highRaw = highN > 0 ? max(0.0, min(1.0, (highSum / Double(highN)) * scale)) : 0

        smoothBass = smoothBass * 0.58 + bassRaw * 0.42
        smoothLowMid = smoothLowMid * 0.62 + lowMidRaw * 0.38
        smoothMid = smoothMid * 0.65 + midRaw * 0.35
        smoothHigh = smoothHigh * 0.65 + highRaw * 0.35

        let musicEnergy = [
            bassRaw * 0.08,
            midRaw * 0.08,
            highRaw * 0.08
        ]
        let musicFlux = [
            max(0.0, max(fluxBands[0] * scale * 0.008, musicEnergy[0] - prevBandEnergy[0])),
            max(0.0, max(fluxBands[1] * scale * 0.008, musicEnergy[1] - prevBandEnergy[1])),
            max(0.0, max(fluxBands[2] * scale * 0.008, musicEnergy[2] - prevBandEnergy[2]))
        ]
        prevBandEnergy = musicEnergy

        let centroid = totalMag > 1e-6 ? weightedFreq / totalMag : 0
        let onsetNorm = max(0.0, min(1.0, totalFlux * scale * 0.25))

        onsetHistory[envHead] = isSilent ? 0.0 : (onsetNorm * 0.65 + bassRaw * 0.35)
        timeHistoryMs[envHead] = timestampMs
        envHead = (envHead + 1) % envCapacity
        if envCount < envCapacity { envCount += 1 }

        frameCounter += 1
        if frameCounter % 10 == 0 && envCount >= 80 && !isSilent {
            estimateBpm()
        } else if isSilent {
            lastBpmConfidence = max(0.0, lastBpmConfidence * 0.90)
            if lastBpmConfidence < 0.15 { lastBpmEstimate = nil }
        }

        let latencyMs = max(0.0, (ProcessInfo.processInfo.systemUptime - t0) * 1000.0)
        return AudioFrameFeatures(
            rms: smoothRms,
            rawRms: rmsRaw,
            rmsDb: rmsDb,
            noiseFloor: noiseFloor,
            bass: smoothBass,
            lowMid: smoothLowMid,
            mid: smoothMid,
            high: smoothHigh,
            spectralCentroidHz: centroid,
            onsetStrength: onsetNorm,
            bpm: lastBpmConfidence >= 0.30 ? lastBpmEstimate : nil,
            bpmConfidence: lastBpmConfidence,
            isSilent: isSilent,
            clipping: clipping,
            sampleRateHz: Int(sampleRate),
            processingLatencyMs: latencyMs,
            timestampMs: timestampMs,
            captureGeneration: captureGeneration,
            musicEnergy: musicEnergy,
            musicFlux: musicFlux
        )
    }

    private func computeFftMagnitudes() {
        let half = fftSize / 2
        #if canImport(Accelerate)
        guard let setup = fftSetup else { return }
        realPart.withUnsafeMutableBufferPointer { rBuf in
            imagPart.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowedBuffer.withUnsafeBufferPointer { wBuf in
                    wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                let normFactor = 1.0 / Float(half)
                magnitudes[0] = abs(split.realp[0]) * normFactor
                for i in 1..<half {
                    let re = split.realp[i]
                    let im = split.imagp[i]
                    magnitudes[i] = sqrt(re * re + im * im) * normFactor
                }
            }
        }
        #else
        for i in 0..<fftSize {
            realPart[i] = Double(windowedBuffer[i])
            imagPart[i] = 0.0
        }
        fftRadix2InPlace(&realPart, &imagPart)
        let normFactor = 1.0 / Double(half)
        for i in 0..<half {
            magnitudes[i] = Float(sqrt(realPart[i] * realPart[i] + imagPart[i] * imagPart[i]) * normFactor)
        }
        #endif
    }

    #if !canImport(Accelerate)
    private func fftRadix2InPlace(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while (j & bit) != 0 {
                j ^= bit
                bit >>= 1
            }
            j |= bit
            if i < j {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }
        var len = 2
        while len <= n {
            let ang = -2.0 * Double.pi / Double(len)
            let wlenR = cos(ang)
            let wlenI = sin(ang)
            var i = 0
            while i < n {
                var wr = 1.0
                var wi = 0.0
                let h = len / 2
                for k in 0..<h {
                    let ur = re[i + k]
                    let ui = im[i + k]
                    let vr = re[i + k + h] * wr - im[i + k + h] * wi
                    let vi = re[i + k + h] * wi + im[i + k + h] * wr
                    re[i + k] = ur + vr
                    im[i + k] = ui + vi
                    re[i + k + h] = ur - vr
                    im[i + k + h] = ui - vi
                    let nextWr = wr * wlenR - wi * wlenI
                    wi = wr * wlenI + wi * wlenR
                    wr = nextWr
                }
                i += len
            }
            len <<= 1
        }
    }
    #endif

    public func estimateBpmFromOnsetSeries(_ values: [Double], sampleIntervalMs: Double) -> (bpm: Double?, confidence: Double) {
        guard values.count >= 40, sampleIntervalMs > 0 else { return (nil, 0) }
        let mean = values.reduce(0, +) / Double(values.count)
        let centered = values.map { $0 - mean }
        let minLag = max(2, Int(((60_000.0 / 190.0) / sampleIntervalMs).rounded()))
        let maxLag = min(values.count / 2, Int(((60_000.0 / 50.0) / sampleIntervalMs).rounded()))
        guard minLag < maxLag else { return (nil, 0) }

        var zeroLag = 0.0
        for x in centered { zeroLag += x * x }
        guard zeroLag >= 1e-6 else { return (nil, 0) }

        var scores = [Double](repeating: -1, count: maxLag + 1)
        var bestLag = minLag
        var bestScore = -1.0
        for lag in minLag...maxLag {
            var acc = 0.0
            for i in 0..<(centered.count - lag) {
                acc += centered[i] * centered[i + lag]
            }
            let score = acc / zeroLag
            scores[lag] = score
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        var bpm = 60_000.0 / (Double(bestLag) * sampleIntervalMs)
        if bpm < 66.0 && bpm * 2.0 <= 165.0 { bpm *= 2.0 }
        if bpm > 175.0 && bpm * 0.5 >= 68.0 { bpm *= 0.5 }
        let confidence = max(0.0, min(1.0, bestScore))
        return confidence >= 0.25 ? (bpm, confidence) : (nil, confidence)
    }

    private func estimateBpm() {
        let count = envCount
        var ordered = [Double](repeating: 0, count: count)
        var dtSum = 0.0
        var dtN = 0
        for i in 0..<count {
            let idx = (envHead - count + i + envCapacity) % envCapacity
            ordered[i] = onsetHistory[idx]
            if i > 0 {
                let prevIdx = (envHead - count + i - 1 + envCapacity) % envCapacity
                let dt = Double(timeHistoryMs[idx] - timeHistoryMs[prevIdx])
                if dt >= 5.0 && dt <= 200.0 {
                    dtSum += dt
                    dtN += 1
                }
            }
        }
        guard dtN >= 20 else { return }
        let avgDt = dtSum / Double(dtN)
        let (bpm, conf) = estimateBpmFromOnsetSeries(ordered, sampleIntervalMs: avgDt)
        if let bpm = bpm {
            if let prev = lastBpmEstimate {
                let diff = abs(bpm - prev)
                lastBpmEstimate = (diff > 28.0 && conf < 0.55) ? prev : (prev * 0.80 + bpm * 0.20)
            } else {
                lastBpmEstimate = bpm
            }
            lastBpmConfidence = lastBpmConfidence * 0.60 + conf * 0.40
        } else {
            lastBpmConfidence *= 0.85
        }
    }
}
