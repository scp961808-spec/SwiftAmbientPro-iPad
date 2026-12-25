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

    func testReconnectPolicyBoundedExponentialBackoff1s2s4s8sMax10s() {
        let policy = ReconnectPolicy(maximumFailures: 6, sessionLimitMs: 90_000, baseBackoffMs: 1_000, maxBackoffMs: 10_000)
        policy.begin(nowMs: 0)

        let expected: [Int64] = [1_000, 2_000, 4_000, 8_000, 10_000]
        for (idx, expDelay) in expected.enumerated() {
            XCTAssertTrue(policy.afterFailure(nowMs: Int64((idx + 1) * 1_000)))
            XCTAssertEqual(policy.nextBackoffMs(), expDelay)
        }
    }

    func testDisconnectPurgesPendingFramesAndFailedWritesNeverCountAsSent() {
        let q = BleCommandQueue()
        q.enqueue(BleCommand(id: 1, kind: .power, bytes: [0x7E, 0xFF, 0x04, 0x01], generation: 1, createdAtMs: 100), currentGeneration: 1)
        q.enqueue(BleCommand(id: 2, kind: .rgb, bytes: [0x7E, 0xFF, 0x05, 0x03, 0xFF, 0, 0, 0xFF, 0xEF], generation: 1, createdAtMs: 110), currentGeneration: 1)
        XCTAssertEqual(q.depth, 2)

        q.recordSent(hex: "7E FF 04 01", withResponse: true)
        q.recordFailed(rollbackSent: true)
        let purged = q.purgePendingOnDisconnect()

        XCTAssertEqual(purged, 2)
        XCTAssertEqual(q.depth, 0)
        let tel = q.snapshotTelemetry()
        XCTAssertEqual(tel.sent, 0)
        XCTAssertEqual(tel.failed, 1)
        XCTAssertEqual(tel.droppedStale, 2)
        XCTAssertEqual(tel.confirmedByGatt, 0)
        XCTAssertTrue(BleOperationState.inFlightWithResponse(commandId: 1, generation: 1, sentAtMs: 100).isInFlight)
        XCTAssertTrue(BleOperationState.timedOutAmbiguous(commandId: 1, generation: 1).isAmbiguousOrIsolating)
    }

    func testDisconnectErrorDomainAndCodeRecordedInIncidentsJson() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftBleIncidentTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let journal = EventJournal(directoryURL: tmp.appendingPathComponent("logs"), sessionId: "s-ble001", appVersion: "1.0.2", buildNumber: "4")
        journal.log(
            component: "BLE",
            severity: .warn,
            code: "PERIPHERAL_DISCONNECTED",
            message: "The connection has timed out unexpectedly.",
            fields: [
                "maskedId": "****0B67",
                "cause": "CBErrorDomain(6/CBError.connectionTimeout): The connection has timed out unexpectedly.",
                "errorDomain": "CBErrorDomain",
                "errorCode": "6"
            ]
        )
        journal.flush()

        let exporter = DiagnosticExporter()
        let result = try exporter.export(
            journal: journal,
            settings: .default,
            deviceBuild: DeviceBuildInfo(appVersion: "1.0.2", buildNumber: "4"),
            bleTelemetry: BleTelemetryCounters(),
            bleLatency: LatencyStats(sampleCount: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, unit: "ms", note: "test"),
            audioLatency: LatencyStats(sampleCount: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, unit: "ms", note: "test"),
            modeUsageSeconds: [:],
            outputDirectory: tmp.appendingPathComponent("exports"),
            onlyLastSession: true
        )

        let zipData = try Data(contentsOf: result.zipURL)
        let zipText = String(decoding: zipData, as: UTF8.self)
        let unescaped = zipText.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertTrue(unescaped.contains("CBErrorDomain(6/CBError.connectionTimeout)"))
        XCTAssertFalse(unescaped.contains("\"knownCause\" : \"desconocida\""))
        XCTAssertFalse(unescaped.contains("\"knownCause\":\"desconocida\""))
    }

    func testLikelyLedDeviceNameMatchesLedBleElkBledomAndTriones() {
        XCTAssertTrue(ProtocolRegistry.isLikelyLedDeviceName("LEDBLE-00"))
        XCTAssertTrue(ProtocolRegistry.isLikelyLedDeviceName("LED-BLE-01"))
        XCTAssertTrue(ProtocolRegistry.isLikelyLedDeviceName("ELK-BLEDOM"))
        XCTAssertTrue(ProtocolRegistry.isLikelyLedDeviceName("Triones-ABCD"))
        XCTAssertTrue(ProtocolRegistry.isLikelyLedDeviceName("QHM-0123"))
        XCTAssertTrue(LedBleFfe0Profile().matchesName("Triones-ABCD"))
        XCTAssertFalse(ProtocolRegistry.isLikelyLedDeviceName("iPhone de Juan"))
    }

    func testRouteChangeCategoryAndOverrideDoNotInterruptBleMusicCadence() {
        let sm = AudioCaptureStateMachine(selfReconfigureCooldownMs: 1_500, routeChangeDebounceMs: 1_500)
        let scheduler = PredictiveBleScheduler(minWriteGapMs: 50, defaultCadenceMs: 100, maxCadenceMs: 350)
        let q = BleCommandQueue()
        let micSig = AudioRouteSignature(inputPortType: "MicrophoneBuiltIn", inputPortUID: "Built-In Mic", sampleRate: 44_100)

        guard let p = sm.requestStart() else { return XCTFail("Expected start token") }
        XCTAssertTrue(sm.beginStarting(permissionGeneration: p, granted: true, nowMs: 100))
        sm.markRunning(signature: micSig, nowMs: 150)

        // Category change & override with same port.uid do not disrupt active music capture or BLE dispatch
        XCTAssertFalse(sm.evaluateRouteChange(kind: .categoryChange, newSignature: micSig, nowMs: 2_000).shouldRestart)
        XCTAssertFalse(sm.evaluateRouteChange(kind: .override, newSignature: micSig, nowMs: 2_100).shouldRestart)

        q.enqueue(BleCommand(id: 1, kind: .beatRgb, bytes: [0x7E, 0xFF, 0x05, 0x03, 0xFF, 0, 0, 0xFF, 0xEF], generation: 1, createdAtMs: 2_100), currentGeneration: 1)
        XCTAssertTrue(scheduler.canWriteNow(nowMs: 2_100))
        let dispatched = q.dequeueNext(nowMs: 2_100, currentGeneration: 1)
        XCTAssertNotNil(dispatched)
        q.recordSent(hex: FrameUtils.toHexString(dispatched!.bytes), withResponse: false)
        scheduler.recordWriteSuccess(nowMs: 2_100, latencyMs: 0)
        // Enforce minWriteGapMs >= 50 ms even for A8X music mode
        XCTAssertFalse(scheduler.canWriteNow(nowMs: 2_140))
        XCTAssertEqual(q.snapshotTelemetry().confirmedByGatt, 0)
        XCTAssertEqual(q.snapshotTelemetry().writesWithoutResponse, 1)
    }

    func testAdvanceModeDropsPendingRgbWithoutDroppingControlOrCountingSent() {
        let q = BleCommandQueue()
        q.enqueue(BleCommand(id: 1, kind: .brightness, bytes: [0x7E, 0xFF, 0x01, 0x32, 0, 0xFF, 0xFF, 0xFF, 0xEF], generation: 1, createdAtMs: 100), currentGeneration: 1)
        q.enqueue(BleCommand(id: 2, kind: .rgb, bytes: [0x7E, 0xFF, 0x05, 0x03, 0xFF, 0, 0, 0xFF, 0xEF], generation: 1, createdAtMs: 110), currentGeneration: 1)
        XCTAssertEqual(q.depth, 2)

        q.dropPendingRgbFrames()
        XCTAssertEqual(q.depth, 1)

        let next = q.dequeueNext(nowMs: 120, currentGeneration: 1)
        XCTAssertEqual(next?.kind, .brightness)
        XCTAssertNil(q.dequeueNext(nowMs: 120, currentGeneration: 1))

        let tel = q.snapshotTelemetry()
        XCTAssertEqual(tel.droppedStale, 1)
        XCTAssertEqual(tel.sent, 0)
        XCTAssertEqual(tel.confirmedByGatt, 0)
    }

    func testCompactJournalSuppressesRgbFramesButKeepsPowerControlAndWarnings() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftCompactParityTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let logsDir = tmp.appendingPathComponent("logs")

        let journal = EventJournal(directoryURL: logsDir, sessionId: "s-cmp01", appVersion: "1.0.2", buildNumber: "4")
        journal.setAdvancedDiagnostics(false)
        journal.log(component: "BLE", severity: .info, code: "RGB_QUEUED", message: "#FF0000", fields: ["kind": "RGB"])
        journal.log(component: "BLE", severity: .info, code: "RGB_QUEUED", message: "#00FF00", fields: ["kind": "BEAT_RGB"])
        journal.log(component: "BLE", severity: .info, code: "RGB_QUEUED", message: "power_on", fields: ["kind": "POWER"])
        journal.log(component: "BLE", severity: .warn, code: "WRITE_TIMEOUT_DEGRADED_CADENCE", message: "timeout aislado")
        journal.flush()

        let text = try String(contentsOf: logsDir.appendingPathComponent("events.ndjson"), encoding: .utf8)
        XCTAssertFalse(text.contains("#FF0000"))
        XCTAssertFalse(text.contains("#00FF00"))
        XCTAssertTrue(text.contains("power_on"))
        XCTAssertTrue(text.contains("WRITE_TIMEOUT_DEGRADED_CADENCE"))
    }
}
