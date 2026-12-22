import Foundation

public struct AudioFrameFeatures: Equatable {
    public let rms: Double
    public let rawRms: Double
    public let rmsDb: Double
    public let noiseFloor: Double
    public let bass: Double
    public let lowMid: Double
    public let mid: Double
    public let high: Double
    public let spectralCentroidHz: Double
    public let onsetStrength: Double
    public let bpm: Double?
    public let bpmConfidence: Double
    public let isSilent: Bool
    public let clipping: Bool
    public let sampleRateHz: Int
    public let processingLatencyMs: Double
    public let timestampMs: Int64
    public let captureGeneration: Int64
    /// Energies for [bass, mid, high] feeding ThreeBandMusicEngine
    public let musicEnergy: [Double]
    /// Positive spectral flux for [bass, mid, high]
    public let musicFlux: [Double]

    public init(
        rms: Double = 0,
        rawRms: Double = 0,
        rmsDb: Double = -96,
        noiseFloor: Double = 0.0025,
        bass: Double = 0,
        lowMid: Double = 0,
        mid: Double = 0,
        high: Double = 0,
        spectralCentroidHz: Double = 0,
        onsetStrength: Double = 0,
        bpm: Double? = nil,
        bpmConfidence: Double = 0,
        isSilent: Bool = true,
        clipping: Bool = false,
        sampleRateHz: Int = 44100,
        processingLatencyMs: Double = 0,
        timestampMs: Int64 = 0,
        captureGeneration: Int64 = 0,
        musicEnergy: [Double] = [0, 0, 0],
        musicFlux: [Double] = [0, 0, 0]
    ) {
        self.rms = rms
        self.rawRms = rawRms
        self.rmsDb = rmsDb
        self.noiseFloor = noiseFloor
        self.bass = bass
        self.lowMid = lowMid
        self.mid = mid
        self.high = high
        self.spectralCentroidHz = spectralCentroidHz
        self.onsetStrength = onsetStrength
        self.bpm = bpm
        self.bpmConfidence = bpmConfidence
        self.isSilent = isSilent
        self.clipping = clipping
        self.sampleRateHz = sampleRateHz
        self.processingLatencyMs = processingLatencyMs
        self.timestampMs = timestampMs
        self.captureGeneration = captureGeneration
        self.musicEnergy = musicEnergy
        self.musicFlux = musicFlux
    }
}
