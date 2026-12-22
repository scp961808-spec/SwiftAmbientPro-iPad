import XCTest
@testable import SwiftAmbientCore

final class DiagnosticsTests: XCTestCase {
    func testCompactModeSuppressesPerFrameInfoLogsAndExportsValidZip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftDiagTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let journal = EventJournal(directoryURL: tmp.appendingPathComponent("logs"), sessionId: "s-test01")
        journal.log(component: "BLE", severity: .info, code: "RGB_QUEUED", message: "#FF0000")
        journal.log(component: "BLE", severity: .info, code: "WRITE_CONFIRMED", message: "ok")
        journal.log(component: "BLE", severity: .error, code: "WRITE_TIMEOUT", message: "timeout")
        journal.flush()

        let exporter = DiagnosticExporter()
        let result = try exporter.export(
            journal: journal,
            settings: .default,
            deviceBuild: DeviceBuildInfo(syntheticData: true),
            bleTelemetry: BleTelemetryCounters(),
            bleLatency: LatencyStats(sampleCount: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, unit: "ms", note: "synthetic"),
            audioLatency: LatencyStats(sampleCount: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, unit: "ms", note: "synthetic"),
            modeUsageSeconds: ["EFFECT": 120.0],
            outputDirectory: tmp.appendingPathComponent("exports")
        )
        XCTAssertEqual(result.eventCount, 1) // Only WRITE_TIMEOUT persisted in compact mode
        XCTAssertEqual(result.errorCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.zipURL.path))
        XCTAssertGreaterThan(result.byteSize, 500)
    }
}
