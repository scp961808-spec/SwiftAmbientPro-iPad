import XCTest
@testable import SwiftAmbientCore

final class BleSchedulerTests: XCTestCase {
    func testPowerJumpsAheadOfRgbFrames() {
        let q = BleCommandQueue()
        q.enqueue(BleCommand(id: 1, kind: .rgb, bytes: [1, 2, 3], generation: 1, createdAtMs: 100), currentGeneration: 1)
        q.enqueue(BleCommand(id: 2, kind: .power, bytes: [0x7E, 0xFF, 0x04, 0x00], generation: 1, createdAtMs: 105), currentGeneration: 1)
        let first = q.dequeueNext(nowMs: 110, currentGeneration: 1)
        XCTAssertEqual(first?.kind, .power)
        XCTAssertNil(q.dequeueNext(nowMs: 110, currentGeneration: 1)) // Stale RGB invalidated by power
    }

    func testIsolatedTimeoutDoesNotDegradeSession() {
        let scheduler = PredictiveBleScheduler(minWriteGapMs: 50, defaultCadenceMs: 100, maxCadenceMs: 350)
        XCTAssertFalse(scheduler.recordWriteFailure(nowMs: 1000, isTimeout: true)) // 1st timeout
        XCTAssertFalse(scheduler.recordWriteFailure(nowMs: 1500, isTimeout: true)) // 2nd timeout
        XCTAssertGreaterThan(scheduler.adaptiveCadenceMs, 100)
        XCTAssertTrue(scheduler.recordWriteFailure(nowMs: 2000, isTimeout: true))  // 3rd timeout isolates
    }

    func testReconnectPolicyRespectsManualDisconnect() {
        let policy = ReconnectPolicy()
        policy.begin(nowMs: 1000)
        policy.pauseByUser()
        XCTAssertFalse(policy.afterFailure(nowMs: 2000))
        XCTAssertFalse(policy.canAttempt(nowMs: 2000))
    }
}
