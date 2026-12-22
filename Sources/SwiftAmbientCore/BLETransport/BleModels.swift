import Foundation

public enum BleConnectionState: String, Codable, Equatable {
    case disconnected = "DISCONNECTED"
    case scanning = "SCANNING"
    case connecting = "CONNECTING"
    case discovering = "DISCOVERING"
    case ready = "READY"
    case degraded = "DEGRADED"
    case suspended = "SUSPENDED"

    public var displayName: String {
        switch self {
        case .disconnected: return "Desconectado"
        case .scanning: return "Buscando controlador"
        case .connecting: return "Conectando"
        case .discovering: return "Descubriendo servicios"
        case .ready: return "Listo"
        case .degraded: return "Degradado (aislando sesión)"
        case .suspended: return "Suspendido"
        }
    }
}

/// Safe operation state machine preventing late callbacks from validating newer commands.
public enum BleOperationState: Equatable {
    case idle
    case inFlightWithResponse(commandId: UInt64, generation: Int64, sentAtMs: Int64)
    case timedOutAmbiguous(commandId: UInt64, generation: Int64)
    case isolating(reason: String)
}

public enum BleCommandKind: String, Codable, Equatable {
    case handshake = "HANDSHAKE"
    case power = "POWER"
    case brightness = "BRIGHTNESS"
    case speed = "SPEED"
    case nativeEffect = "NATIVE_EFFECT"
    case rgb = "RGB"
    case beatRgb = "BEAT_RGB"

    public var priority: Int {
        switch self {
        case .handshake: return 100
        case .power: return 90
        case .brightness, .speed, .nativeEffect: return 60
        case .beatRgb: return 20
        case .rgb: return 10
        }
    }

    public var isControlCommand: Bool {
        priority >= 60
    }
}

public struct BleCommand: Equatable {
    public let id: UInt64
    public let kind: BleCommandKind
    public let bytes: [UInt8]
    public let generation: Int64
    public let createdAtMs: Int64
    public let maxAgeMs: Int64
    public let requiresResponse: Bool?
    public let label: String

    public init(
        id: UInt64,
        kind: BleCommandKind,
        bytes: [UInt8],
        generation: Int64,
        createdAtMs: Int64,
        maxAgeMs: Int64 = 1_000,
        requiresResponse: Bool? = nil,
        label: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.bytes = bytes
        self.generation = generation
        self.createdAtMs = createdAtMs
        self.maxAgeMs = maxAgeMs
        self.requiresResponse = requiresResponse
        self.label = label
    }
}

/// Explicitly separated BLE telemetry counters (v1.0.1).
/// `writesWithoutResponse` is NEVER counted as `confirmedByGatt`.
public struct BleTelemetryCounters: Codable, Equatable {
    public var generated: Int64 = 0
    public var queued: Int64 = 0
    public var deduped: Int64 = 0
    public var droppedStale: Int64 = 0
    public var droppedOverflow: Int64 = 0
    public var sent: Int64 = 0
    public var writesWithoutResponse: Int64 = 0
    public var acceptedByCoreBluetooth: Int64 = 0
    public var confirmedByGatt: Int64 = 0
    public var failed: Int64 = 0
    public var timeouts: Int64 = 0
    public var manualPhysicalConfirmations: Int64 = 0
    public var staleCallbacksIgnored: Int64 = 0
    public var ambiguousSessionIsolations: Int64 = 0
    public var lastPhysicalObservationNote: String = "Pendiente de confirmación manual (BLE ≠ salida física)"
    public var lastHex: String = "—"

    public init() {}
}
