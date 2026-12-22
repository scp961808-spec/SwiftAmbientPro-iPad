import XCTest
@testable import SwiftAmbientCore

final class DspAndSyntheticAudioTests: XCTestCase {
    func testSilenceDetection() {
        let dsp = DspPipeline(sampleRate: 44_100, fftSize: 1024, highPassForCarMic: true)
        let zeros = [Float](repeating: 0, count: 1024)
        let f = dsp.process(samples: zeros, timestampMs: 100)
        XCTAssertTrue(f.isSilent)
        XCTAssertFalse(f.clipping)
        XCTAssertLessThan(f.rmsDb, -90.0)
    }

    func testClippingDetection() {
        let dsp = DspPipeline(sampleRate: 44_100, fftSize: 1024, highPassForCarMic: false)
        let clipped = [Float](repeating: 0.99, count: 1024)
        let f = dsp.process(samples: clipped, timestampMs: 100)
        XCTAssertTrue(f.clipping)
        XCTAssertFalse(f.isSilent)
    }

    func testSynthetic120BpmAutocorrelation() {
        let dsp = DspPipeline(sampleRate: 44_100, fftSize: 1024)
        // 120 BPM = 500 ms interval; with 25 ms hop = 20 frames per beat
        var series = [Double](repeating: 0, count: 200)
        for i in stride(from: 0, to: 200, by: 20) {
            series[i] = 1.0
        }
        let (bpm, conf) = dsp.estimateBpmFromOnsetSeries(series, sampleIntervalMs: 25.0)
        XCTAssertNotNil(bpm)
        XCTAssertEqual(bpm!, 120.0, accuracy: 6.0)
        XCTAssertGreaterThan(conf, 0.5)
    }
}
