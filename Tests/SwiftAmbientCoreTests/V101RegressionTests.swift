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

        // After 20s dwell (from 110.0 to 131.0 = 21.0 s) -> steps down ONE level to .serious (not straight to .nominal)
        let step1 = thermal.update(reportedLevel: .nominal, monotonicSeconds: 131.0)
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

    func testRouteChangeCategoryChangeAndOverrideAfterMicStartDoNotStopCaptureAndFftProcessesBuffers() {
        let sm = AudioCaptureStateMachine(selfReconfigureCooldownMs: 1_500, routeChangeDebounceMs: 1_500)
        let builtInMic = AudioRouteSignature(
            inputPortType: "MicrophoneBuiltIn",
            inputPortUID: "Built-In Microphone",
            sampleRate: 44_100
        )

        guard let permGen = sm.requestStart() else {
            return XCTFail("Expected start permission token")
        }
        XCTAssertTrue(sm.beginStarting(permissionGeneration: permGen, granted: true, nowMs: 1_000))
        sm.markRunning(signature: builtInMic, nowMs: 1_050)
        let startGen = sm.captureGeneration

        var micStopCount = 0
        var ignoredCount = 0
        let testNotificationName = Notification.Name("SwiftAmbientTestRouteChange-\(UUID().uuidString)")
        let timestamps: [Int64] = [1_097, 5_000, 5_100, 5_200, 5_300]
        var tsIndex = 0

        let observer = NotificationCenter.default.addObserver(forName: testNotificationName, object: nil, queue: nil) { note in
            let kind = AudioCaptureStateMachine.parseRouteChangeKind(from: note.userInfo)
            let nowMs = timestamps[min(tsIndex, timestamps.count - 1)]
            tsIndex += 1
            let decision = sm.evaluateRouteChange(kind: kind, newSignature: builtInMic, nowMs: nowMs)
            if decision.shouldRestart {
                micStopCount += 1
                _ = sm.requestStop(nowMs: nowMs)
            } else {
                ignoredCount += 1
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Simulate build 2 failure mode: .categoryChange (3) at ~47 ms after MIC_START, then .override (4),
        // .routeConfigurationChange (8), .noSuitableRouteForCategory (7), and repeated .categoryChange (3)
        let reasons: [UInt] = [3, 3, 4, 8, 7]
        for rawReason in reasons {
            NotificationCenter.default.post(
                name: testNotificationName,
                object: nil,
                userInfo: [AudioCaptureStateMachine.routeChangeReasonKey: rawReason]
            )
        }

        XCTAssertEqual(micStopCount, 0)
        XCTAssertEqual(ignoredCount, reasons.count)
        XCTAssertEqual(sm.state, .running)
        XCTAssertEqual(sm.captureGeneration, startGen)

        // Verify 1024-pt FFT pipeline processes continuous frames and feeds ThreeBandMusicEngine without reset
        let dsp = DspPipeline(sampleRate: 44_100, fftSize: 1024, highPassForCarMic: true)
        let rhythm = ThreeBandMusicEngine()
        let sineBuffer: [Float] = (0..<1024).map { i in
            Float(0.6 * sin(2.0 * Double.pi * 95.0 * Double(i) / 44_100.0))
        }

        var processedCount = 0
        var lastFeatures: AudioFrameFeatures?
        for frameIdx in 0..<12 {
            let ts = Int64(1_100 + frameIdx * 23)
            let features = dsp.process(samples: sineBuffer, count: 1024, timestampMs: ts, captureGeneration: startGen)
            rhythm.observe(features)
            processedCount += 1
            lastFeatures = features
        }

        XCTAssertEqual(processedCount, 12)
        XCTAssertNotNil(lastFeatures)
        XCTAssertFalse(lastFeatures!.isSilent)
        XCTAssertGreaterThan(lastFeatures!.bass, 0.0)

        let output = rhythm.render(nowMs: 1_360, dtSeconds: 0.023, maxBrightness: 0.8)
        XCTAssertGreaterThan(output.rgb.r + output.rgb.g + output.rgb.b, 0)
    }

    func testRealPortUidChangeApplies1500msDebounceAndValidatesCaptureGeneration() {
        let sm = AudioCaptureStateMachine(selfReconfigureCooldownMs: 1_500, routeChangeDebounceMs: 1_500)
        let builtInMic = AudioRouteSignature(inputPortType: "MicrophoneBuiltIn", inputPortUID: "Built-In Mic", sampleRate: 44_100)
        let headsetMic = AudioRouteSignature(inputPortType: "MicrophoneWired", inputPortUID: "Wired Headset Mic", sampleRate: 48_000)

        guard let permGen = sm.requestStart() else { return XCTFail("Expected start token") }
        XCTAssertTrue(sm.beginStarting(permissionGeneration: permGen, granted: true, nowMs: 1_000))
        sm.markRunning(signature: builtInMic, nowMs: 1_050)

        // Real port.uid change after cooldown schedules a debounced restart
        let firstDecision = sm.evaluateRouteChange(kind: .newDeviceAvailable, newSignature: headsetMic, nowMs: 3_000)
        XCTAssertTrue(firstDecision.shouldRestart)
        guard let reservedGen = sm.scheduleRouteRestart(nowMs: 3_000) else { return XCTFail("Expected reserved generation") }

        // Overlapping route change inside 1500 ms debounce window must be ignored
        let overlapped = sm.evaluateRouteChange(kind: .newDeviceAvailable, newSignature: builtInMic, nowMs: 3_500)
        XCTAssertFalse(overlapped.shouldRestart)

        // Stale generation cannot restart
        XCTAssertNil(sm.beginDeferredRouteRestart(expectedGeneration: reservedGen + 99, nowMs: 4_600))

        // Valid generation starts cleanly and advances captureGeneration
        guard let newGen = sm.beginDeferredRouteRestart(expectedGeneration: reservedGen, nowMs: 4_600) else {
            return XCTFail("Expected valid deferred restart generation")
        }
        XCTAssertGreaterThan(newGen, reservedGen)
        XCTAssertEqual(sm.state, .starting)
    }

    func testCleanSessionShutdownPreventsPreviousSessionUncleanAndResumeRestoresMarker() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftCleanExitTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let logsDir = tmp.appendingPathComponent("logs")

        let s1 = EventJournal(directoryURL: logsDir, sessionId: "s-first1", appVersion: "1.0.2", buildNumber: "4")
        s1.markCleanShutdown(reason: "will_resign_active")
        // Idempotent second call (e.g. didEnterBackground after willResignActive)
        s1.markCleanShutdown(reason: "did_enter_background")

        let markerURL = logsDir.appendingPathComponent("active_session.marker")
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        let eventsText = try String(contentsOf: logsDir.appendingPathComponent("events.ndjson"), encoding: .utf8)
        let cleanExitOccurrences = eventsText.components(separatedBy: "SESSION_CLEAN_EXIT").count - 1
        XCTAssertEqual(cleanExitOccurrences, 1)

        // Reopening after clean exit must NOT emit PREVIOUS_SESSION_UNCLEAN
        let s2 = EventJournal(directoryURL: logsDir, sessionId: "s-second", appVersion: "1.0.2", buildNumber: "4")
        s2.flush()
        let afterReopen = try String(contentsOf: logsDir.appendingPathComponent("events.ndjson"), encoding: .utf8)
        XCTAssertFalse(afterReopen.contains("PREVIOUS_SESSION_UNCLEAN"))

        // Clean exit followed by foreground resume restores the active session marker
        s2.markCleanShutdown(reason: "did_enter_background")
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        s2.markSessionResumed()
        s2.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
    }
}
