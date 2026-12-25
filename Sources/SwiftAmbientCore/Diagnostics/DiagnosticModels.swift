import Foundation

public enum DiagnosticSeverity: String, Codable, Equatable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
    case fatal = "FATAL"
}

public struct DiagnosticEvent: Codable, Equatable {
    public let schemaVersion: Int
    public let sessionId: String
    public let eventId: UInt64
    public let timestampUtc: String
    public let monotonicMs: Int64
    public let appVersion: String
    public let buildNumber: String
    public let component: String
    public let severity: DiagnosticSeverity
    public let code: String
    public let message: String
    public let fields: [String: String]

    public init(
        schemaVersion: Int = 1,
        sessionId: String,
        eventId: UInt64,
        timestampUtc: String,
        monotonicMs: Int64,
        appVersion: String,
        buildNumber: String,
        component: String,
        severity: DiagnosticSeverity,
        code: String,
        message: String,
        fields: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.sessionId = sessionId
        self.eventId = eventId
        self.timestampUtc = timestampUtc
        self.monotonicMs = monotonicMs
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.component = component
        self.severity = severity
        self.code = code
        self.message = message
        self.fields = fields
    }
}

public struct DeviceBuildInfo: Codable, Equatable {
    public let appName: String
    public let bundleIdentifier: String
    public let appVersion: String
    public let buildNumber: String
    public let schemaVersion: Int
    public let deviceModel: String
    public let osVersion: String
    public let architecture: String
    public let syntheticData: Bool
    public let functionalState: String
    public let unmeasurableMetricsNote: String

    public init(
        appName: String = "Swift Ambient Pro iPad Edition",
        bundleIdentifier: String = "com.swiftambientpro.ipad",
        appVersion: String = "1.0.2",
        buildNumber: String = "4",
        schemaVersion: Int = 1,
        deviceModel: String = "iPad Air 2 (Wi-Fi)",
        osVersion: String = "iPadOS 15.x",
        architecture: String = "arm64",
        syntheticData: Bool = false,
        functionalState: String = "ready",
        unmeasurableMetricsNote: String = "El sistema no expone temperatura exacta en °C ni consumo eléctrico en W desde APIs públicas; se reporta ProcessInfo.thermalState y estado de batería disponible."
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.schemaVersion = schemaVersion
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.architecture = architecture
        self.syntheticData = syntheticData
        self.functionalState = functionalState
        self.unmeasurableMetricsNote = unmeasurableMetricsNote
    }
}

public struct IncidentRecord: Codable, Equatable {
    public let timestampUtc: String
    public let sessionId: String
    public let severity: DiagnosticSeverity
    public let component: String
    public let code: String
    public let message: String
    public let knownCause: String
}

public struct LatencyStats: Codable, Equatable {
    public let sampleCount: Int
    public let p50Ms: Double
    public let p95Ms: Double
    public let p99Ms: Double
    public let unit: String
    public let note: String

    public init(
        sampleCount: Int,
        p50Ms: Double,
        p95Ms: Double,
        p99Ms: Double,
        unit: String,
        note: String
    ) {
        self.sampleCount = sampleCount
        self.p50Ms = p50Ms
        self.p95Ms = p95Ms
        self.p99Ms = p99Ms
        self.unit = unit
        self.note = note
    }
}

public struct DiagnosticMetricsSnapshot: Codable, Equatable {
    public let schemaVersion: Int
    public let totalEvents: Int64
    public let droppedEvents: Int64
    public let bySeverity: [String: Int64]
    public let byComponent: [String: Int64]
    public let bleTelemetry: BleTelemetryCounters
    public let bleWriteLatency: LatencyStats
    public let audioDspLatency: LatencyStats
    public let modeUsageSeconds: [String: Double]
    public let missingOrUnavailableMetrics: [String]
}
