import XCTest
@testable import SwiftAmbientCore

final class V102RegressionTests: XCTestCase {
    func testLedCar00MatchesLedBleAndNotLedDmx() {
        let ledBle = LedBleFfe0Profile()
        let ledDmx = LedDmx7bProfile()

        XCTAssertTrue(ledBle.matchesName("LEDCAR-00-1989"))
        XCTAssertTrue(ledBle.matchesName("LEDCAR-00"))
        XCTAssertFalse(ledDmx.matchesName("LEDCAR-00-1989"))
        XCTAssertFalse(ledDmx.matchesName("LEDCAR-00"))

        XCTAssertTrue(ledDmx.matchesName("LEDCAR-01"))
        XCTAssertTrue(ledDmx.matchesName("LEDDMX-00"))
        XCTAssertFalse(ledBle.matchesName("LEDCAR-01"))
    }

    func testPreferredProfileIsRespectedWhenCompatible() {
        let ffe0WithWrite = [
            DiscoveredGattService(
                uuid: "0000FFE0-0000-1000-8000-00805F9B34FB",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "0000FFE1-0000-1000-8000-00805F9B34FB", properties: ["write", "writeWithoutResponse", "notify"])
                ]
            )
        ]

        let result = ProtocolRegistry.selectProfile(
            preferredProfileId: "ledble_ffe0_v1",
            deviceName: "LEDDMX-00",
            services: ffe0WithWrite
        )
        XCTAssertEqual(result.profileId, "ledble_ffe0_v1")
        XCTAssertEqual(result.requestedProfileId, "ledble_ffe0_v1")
        XCTAssertEqual(result.appliedReason, "preferencia_explicita_compatible")
        XCTAssertFalse(result.usedFallback)
        XCTAssertNil(result.mismatchReason)
        XCTAssertTrue(result.compatibleProfileIds.contains("ledble_ffe0_v1"))
        XCTAssertTrue(result.compatibleProfileIds.contains("ledble_ffe0_ch0_v1"))
        XCTAssertTrue(result.compatibleProfileIds.contains("leddmx_7b_v1"))
        XCTAssertFalse(result.compatibleProfileIds.contains("elk_fff0_v1"))
    }

    func testIncompatiblePreferredProfileReportsMismatchReason() {
        let ffe0WithWrite = [
            DiscoveredGattService(
                uuid: "0000FFE0-0000-1000-8000-00805F9B34FB",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "0000FFE1-0000-1000-8000-00805F9B34FB", properties: ["write", "notify"])
                ]
            )
        ]

        let result = ProtocolRegistry.selectProfile(
            preferredProfileId: "elk_fff0_v1",
            deviceName: "LEDCAR-00-1989",
            services: ffe0WithWrite
        )
        XCTAssertEqual(result.requestedProfileId, "elk_fff0_v1")
        XCTAssertEqual(result.profileId, "ledble_ffe0_v1")
        XCTAssertTrue(result.usedFallback)
        XCTAssertNotNil(result.mismatchReason)
        XCTAssertTrue(result.mismatchReason?.contains("FFF0") == true)
    }

    func testReadOnlyCharacteristicIsNotMarkedCompatibleForWrite() {
        let readOnlyFfe0 = [
            DiscoveredGattService(
                uuid: "0000FFE0-0000-1000-8000-00805F9B34FB",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "0000FFE1-0000-1000-8000-00805F9B34FB", properties: ["read", "notify"])
                ]
            )
        ]
        XCTAssertTrue(ProtocolRegistry.compatibleProfiles(for: readOnlyFfe0).isEmpty)
    }

    func testBleConnectionStateIncludesInitializingDistinctFromReady() {
        XCTAssertNotEqual(BleConnectionState.discovering, BleConnectionState.initializing)
        XCTAssertNotEqual(BleConnectionState.initializing, BleConnectionState.ready)
        XCTAssertEqual(BleConnectionState.initializing.rawValue, "INITIALIZING")
    }

    func testTelemetrySeparatesControllerResponsesAndNoChangeReports() {
        let q = BleCommandQueue()
        q.recordSent(hex: "7E FF 05 03 FF 00 00 FF EF", withResponse: true)
        q.recordGattConfirmed()
        q.recordControllerResponse(hex: "2A 05 00 00 00 00 00 00 AF")
        q.recordManualNoChangeReport(note: "No cambió nada")

        let t = q.snapshotTelemetry()
        XCTAssertEqual(t.sent, 1)
        XCTAssertEqual(t.confirmedByGatt, 1)
        XCTAssertEqual(t.controllerResponses, 1)
        XCTAssertEqual(t.manualPhysicalConfirmations, 0)
        XCTAssertEqual(t.manualNoChangeReports, 1)
        XCTAssertEqual(t.lastControllerResponseHex, "2A 05 00 00 00 00 00 00 AF")
    }

    func testAppSettingsV101BackwardCompatibilityAndAnonymization() throws {
        let legacyJson = """
        {
          "mode": "OFF",
          "selectedEffectId": "arcoiris_pastel",
          "effectCycleSeconds": 52,
          "solidColor": {"r": 130, "g": 60, "b": 255},
          "brightnessPercent": 60,
          "nightModeEnabled": false,
          "autoReconnectEnabled": true,
          "preferredProfileId": "ledble_ffe0_v1",
          "lastPeripheralMaskedId": "****0B67",
          "micInputGain": 1,
          "micNoiseGateMultiplier": 1.45,
          "musicFloorBrightness": 0.1,
          "offInSilence": false,
          "favorites": [{"r": 255, "g": 24, "b": 24}],
          "advancedDiagnosticsEnabled": true,
          "maxDiagnosticsBytes": 52428800
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJson.utf8))
        XCTAssertEqual(decoded.mode, .off)
        XCTAssertEqual(decoded.preferredProfileId, "ledble_ffe0_v1")
        XCTAssertEqual(decoded.selectedPeripheralId, "")

        var withRawId = decoded
        withRawId.selectedPeripheralId = "12345678-ABCD-1234-ABCD-123456780B67"
        let anon = withRawId.anonymizedCopy()
        XCTAssertEqual(anon.selectedPeripheralId, "****0B67")
    }

    func testAudioStateMachinePreventsRouteChangeLoopAndStalePermissions() {
        let sm = AudioCaptureStateMachine(selfReconfigureCooldownMs: 1_500, routeChangeDebounceMs: 1_500)
        let micSig = AudioRouteSignature(inputPortType: "MicrophoneBuiltIn", inputPortUID: "Built-In Mic", sampleRate: 44100)

        // Start once; duplicate start must be ignored.
        guard let g1 = sm.requestStart() else {
            return XCTFail("Expected first start token")
        }
        XCTAssertNil(sm.requestStart())

        // Stop before permission callback returns; stale permission must NOT start capture.
        _ = sm.requestStop(nowMs: 1_000)
        XCTAssertFalse(sm.beginStarting(permissionGeneration: g1, granted: true, nowMs: 1_100))
        XCTAssertEqual(sm.state, .stopped)

        // Normal start flow.
        guard let g2 = sm.requestStart() else {
            return XCTFail("Expected second start token")
        }
        XCTAssertTrue(sm.beginStarting(permissionGeneration: g2, granted: true, nowMs: 2_000))
        // Self-reconfiguration route change must be ignored.
        XCTAssertFalse(sm.evaluateRouteChange(kind: .categoryChange, newSignature: micSig, nowMs: 2_050).shouldRestart)

        sm.markRunning(signature: micSig, nowMs: 2_100)
        // Within 1.5 s cooldown window -> ignore.
        XCTAssertFalse(sm.evaluateRouteChange(kind: .oldDeviceUnavailable, newSignature: micSig, nowMs: 3_000).shouldRestart)

        // After cooldown, same port.uid on categoryChange / override / routeConfigurationChange / noSuitableRoute -> ignore!
        XCTAssertFalse(sm.evaluateRouteChange(kind: .categoryChange, newSignature: micSig, nowMs: 5_000).shouldRestart)
        XCTAssertFalse(sm.evaluateRouteChange(kind: .override, newSignature: micSig, nowMs: 5_100).shouldRestart)
        XCTAssertFalse(sm.evaluateRouteChange(kind: .routeConfigurationChange, newSignature: micSig, nowMs: 5_200).shouldRestart)
        XCTAssertFalse(sm.evaluateRouteChange(kind: .noSuitableRouteForCategory, newSignature: micSig, nowMs: 5_250).shouldRestart)

        // Sample-rate-only categoryChange on the SAME port.uid is ignored; real hardware unplug or port.uid change restarts.
        let samePortDifferentRate = AudioRouteSignature(inputPortType: "MicrophoneBuiltIn", inputPortUID: "Built-In Mic", sampleRate: 48000)
        XCTAssertFalse(sm.evaluateRouteChange(kind: .categoryChange, newSignature: samePortDifferentRate, nowMs: 5_300).shouldRestart)

        let headsetMic = AudioRouteSignature(inputPortType: "MicrophoneWired", inputPortUID: "Headset Mic", sampleRate: 48000)
        XCTAssertTrue(sm.evaluateRouteChange(kind: .newDeviceAvailable, newSignature: headsetMic, nowMs: 5_350).shouldRestart)
        XCTAssertTrue(sm.evaluateRouteChange(kind: .oldDeviceUnavailable, newSignature: micSig, nowMs: 5_400).shouldRestart)
    }
}
