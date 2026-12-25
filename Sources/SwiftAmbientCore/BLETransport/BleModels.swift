import Foundation

public enum BleConnectionState: String, Codable, Equatable {
    case disconnected = "DISCONNECTED"
    case scanning = "SCANNING"
    case connecting = "CONNECTING"
    case discovering = "DISCOVERING"
    case initializing = "INITIALIZING"
    case ready = "READY"
    case degraded = "DEGRADED"
    case suspended = "SUSPENDED"

    public var displayName: String {
        switch self {
        case .disconnected: return "Desconectado"
        case .scanning: return "Buscando dispositivos"
        case .connecting: return "Conectando"
        case .discovering: return "Descubriendo servicios"
        case .initializing: return "Inicializando protocolo"
        case .ready: return "Listo para control"
        case .degraded: return "Degradado (aislando sesión)"
        case .suspended: return "Suspendido"
        }
    }
}

public enum BleInitPhase: String, Codable, Equatable {
    case idle = "IDLE"
    case enablingNotifications = "ENABLING_NOTIFICATIONS"
    case sendingHandshake = "SENDING_HANDSHAKE"
    case awaitingHandshakeResponse = "AWAITING_HANDSHAKE_RESPONSE"
    case ready = "READY"
    case failed = "FAILED"

    public var displayName: String {
        switch self {
        case .idle: return "Inactivo"
        case .enablingNotifications: return "Habilitando notificaciones"
        case .sendingHandshake: return "Enviando inicialización"
        case .awaitingHandshakeResponse: return "Esperando respuesta de inicio"
        case .ready: return "Inicializado"
        case .failed: return "Error de inicialización"
        }
    }
}

public struct DiscoveredBleDevice: Identifiable, Codable, Equatable {
    public let id: String
    public let maskedId: String
    public let name: String
    public let rssi: Int
    public let advertisedServices: [String]
    public let isLikelyLed: Bool

    public init(
        id: String,
        maskedId: String,
        name: String,
        rssi: Int,
        advertisedServices: [String] = [],
        isLikelyLed: Bool = false
    ) {
        self.id = id
        self.maskedId = maskedId
        self.name = name
        self.rssi = rssi
        self.advertisedServices = advertisedServices
        self.isLikelyLed = isLikelyLed
    }
}

/// Safe operation state machine preventing late callbacks from validating newer commands.
public enum BleOperationState: Equatable {
    case idle
    case inFlightWithResponse(commandId: UInt64, generation: Int64, sentAtMs: Int64)
    case timedOutAmbiguous(commandId: UInt64, generation: Int64)
    case isolating(reason: String)

    public var isInFlight: Bool {
        if case .inFlightWithResponse = self { return true }
        return false
    }

    public var isAmbiguousOrIsolating: Bool {
        switch self {
        case .timedOutAmbiguous, .isolating: return true
        case .idle, .inFlightWithResponse: return false
        }
    }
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

/// Explicitly separated BLE telemetry counters (v1.0.2).
/// - `writesWithoutResponse` is NEVER counted as `confirmedByGatt`.
/// - `confirmedByGatt` is NEVER counted as `controllerResponses` or physical output.
/// - `manualNoChangeReports` is tracked separately from `manualPhysicalConfirmations`.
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
    public var controllerResponses: Int64 = 0
    public var failed: Int64 = 0
    public var timeouts: Int64 = 0
    public var manualPhysicalConfirmations: Int64 = 0
    public var manualNoChangeReports: Int64 = 0
    public var staleCallbacksIgnored: Int64 = 0
    public var ambiguousSessionIsolations: Int64 = 0
    public var lastPhysicalObservationNote: String = "Pendiente de confirmación manual (BLE ≠ salida física)"
    public var lastHex: String = "—"
    public var lastControllerResponseHex: String = "—"
    public var selectedPeripheralMaskedId: String = "—"
    public var lastPeripheralMaskedId: String = "—"
    public var lastDisconnectCause: String = "—"
    public var requestedProfileId: String = "—"
    public var appliedProfileId: String = "—"
    public var profileSelectionReason: String = "—"
    public var profileMismatchReason: String = ""
    public var initPhase: String = BleInitPhase.idle.rawValue
    public var activeWriteCharUUID: String = "—"
    public var activeNotifyCharUUID: String = "—"
    public var activeWriteMode: String = "—"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generated = try c.decodeIfPresent(Int64.self, forKey: .generated) ?? 0
        queued = try c.decodeIfPresent(Int64.self, forKey: .queued) ?? 0
        deduped = try c.decodeIfPresent(Int64.self, forKey: .deduped) ?? 0
        droppedStale = try c.decodeIfPresent(Int64.self, forKey: .droppedStale) ?? 0
        droppedOverflow = try c.decodeIfPresent(Int64.self, forKey: .droppedOverflow) ?? 0
        sent = try c.decodeIfPresent(Int64.self, forKey: .sent) ?? 0
        writesWithoutResponse = try c.decodeIfPresent(Int64.self, forKey: .writesWithoutResponse) ?? 0
        acceptedByCoreBluetooth = try c.decodeIfPresent(Int64.self, forKey: .acceptedByCoreBluetooth) ?? 0
        confirmedByGatt = try c.decodeIfPresent(Int64.self, forKey: .confirmedByGatt) ?? 0
        controllerResponses = try c.decodeIfPresent(Int64.self, forKey: .controllerResponses) ?? 0
        failed = try c.decodeIfPresent(Int64.self, forKey: .failed) ?? 0
        timeouts = try c.decodeIfPresent(Int64.self, forKey: .timeouts) ?? 0
        manualPhysicalConfirmations = try c.decodeIfPresent(Int64.self, forKey: .manualPhysicalConfirmations) ?? 0
        manualNoChangeReports = try c.decodeIfPresent(Int64.self, forKey: .manualNoChangeReports) ?? 0
        staleCallbacksIgnored = try c.decodeIfPresent(Int64.self, forKey: .staleCallbacksIgnored) ?? 0
        ambiguousSessionIsolations = try c.decodeIfPresent(Int64.self, forKey: .ambiguousSessionIsolations) ?? 0
        lastPhysicalObservationNote = try c.decodeIfPresent(String.self, forKey: .lastPhysicalObservationNote) ?? "Pendiente de confirmación manual (BLE ≠ salida física)"
        lastHex = try c.decodeIfPresent(String.self, forKey: .lastHex) ?? "—"
        lastControllerResponseHex = try c.decodeIfPresent(String.self, forKey: .lastControllerResponseHex) ?? "—"
        selectedPeripheralMaskedId = try c.decodeIfPresent(String.self, forKey: .selectedPeripheralMaskedId) ?? "—"
        lastPeripheralMaskedId = try c.decodeIfPresent(String.self, forKey: .lastPeripheralMaskedId) ?? "—"
        lastDisconnectCause = try c.decodeIfPresent(String.self, forKey: .lastDisconnectCause) ?? "—"
        requestedProfileId = try c.decodeIfPresent(String.self, forKey: .requestedProfileId) ?? "—"
        appliedProfileId = try c.decodeIfPresent(String.self, forKey: .appliedProfileId) ?? "—"
        profileSelectionReason = try c.decodeIfPresent(String.self, forKey: .profileSelectionReason) ?? "—"
        profileMismatchReason = try c.decodeIfPresent(String.self, forKey: .profileMismatchReason) ?? ""
        initPhase = try c.decodeIfPresent(String.self, forKey: .initPhase) ?? BleInitPhase.idle.rawValue
        activeWriteCharUUID = try c.decodeIfPresent(String.self, forKey: .activeWriteCharUUID) ?? "—"
        activeNotifyCharUUID = try c.decodeIfPresent(String.self, forKey: .activeNotifyCharUUID) ?? "—"
        activeWriteMode = try c.decodeIfPresent(String.self, forKey: .activeWriteMode) ?? "—"
    }
}
