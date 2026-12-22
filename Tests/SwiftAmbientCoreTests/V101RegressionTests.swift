import XCTest
@testable import SwiftAmbientCore

final class V101RegressionTests: XCTestCase {
    func testWriteWithoutResponseNeverCountsAsGattConfirmation() {
        let q = BleCommandQueue()
        q.recordSent(hex: "7E FF 05 03 FF 00 00 FF EF", withResponse: false)
        let tel = q.snapshotTelemetry()
        XCTAssertEqual(tel.sent, 1)
        XCTAssertEqual(tel.writesWithoutResponse, 1)
        XCTAssertEqual(tel.confirmedByGatt, 0)
        XCTAssertEqual(tel.manualPhysicalConfirmations, 0)
    }

    func testManualPhysicalConfirmationIsTrackedSeparately() {
        let q = BleCommandQueue()
        q.recordGattConfirmed()
        q.recordManualPhysicalConfirmation(note: "Rojo verificado visualmente")
        let tel = q.snapshotTelemetry()
        XCTAssertEqual(tel.confirmedByGatt, 1)
        XCTAssertEqual(tel.manualPhysicalConfirmations, 1)
    }

    func testThermalProtectionEscalatesImmediatelyAndRecoversProgressively() {
        let thermal = ThermalController(recoveryDwellSeconds: 20.0)
        let c = thermal.update(reportedLevel: .critical, monotonicSeconds: 100.0)
        XCTAssertTrue(c.changed)
        XCTAssertTrue(c.policy.suspendMusicDsp)

        // Too soon to recover
        let stay = thermal.update(reportedLevel: .nominal, monotonicSeconds: 110.0)
        XCTAssertFalse(stay.changed)
        XCTAssertEqual(stay.policy.level, .critical)

        // After 20s dwell -> steps down ONE level to .serious (not straight to .nominal)
        let step1 = thermal.update(reportedLevel: .nominal, monotonicSeconds: 121.0)
        XCTAssertTrue(step1.changed)
        XCTAssertEqual(step1.policy.level, .serious)
        XCTAssertFalse(step1.policy.suspendMusicDsp)
    }

    func testDeviceProfilesRespectPhysicalBleLimits() {
        let a8x = DeviceProfile.selectProfile(machine: "iPad5,3", osVersion: "15.8.8", physicalMemoryMB: 2048)
        let a12 = DeviceProfile.selectProfile(machine: "iPad11,3", osVersion: "16.0", physicalMemoryMB: 3072)
        XCTAssertEqual(a8x.id, .a8x)
        XCTAssertEqual(a8x.fftSize, 1024)
        XCTAssertEqual(a12.id, .a12)
        XCTAssertEqual(a12.fftSize, 2048)
        XCTAssertEqual(a8x.bleMinWriteGapMs, 50)
        XCTAssertEqual(a12.bleMinWriteGapMs, 50)
    }

    func testMusicDiagnosticsAggregatorTracksWithoutPcm() {
        let agg = MusicDiagnosticsAggregator(startSeconds: 0.0)
        let f = AudioFrameFeatures(bass: 0.8, lowMid: 0.4, mid: 0.3, high: 0.2, onsetStrength: 0.5, bpm: 120.0, bpmConfidence: 0.8, isSilent: false)
        agg.recordFrame(f)
        agg.recordDroppedFrame()
        agg.recordDecision(slot: .bassKick, color: Rgb(255, 24, 24), reason: "bass_kick_strong")
        let summary = agg.drainIfReady(nowSeconds: 15.0, intervalSeconds: 10.0)
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.framesAnalyzed, 1)
        XCTAssertEqual(summary?.framesDropped, 1)
        XCTAssertEqual(summary?.bassKicksDetected, 1)
        XCTAssertEqual(summary?.transientsDetected, 1)
        XCTAssertEqual(summary?.lastChangeReason, "bass_kick_strong")
    }
}
