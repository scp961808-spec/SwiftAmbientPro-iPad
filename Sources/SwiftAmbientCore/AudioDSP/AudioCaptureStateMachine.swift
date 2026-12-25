import Foundation

public enum AudioRouteChangeKind: String, Codable, Equatable {
    case unknown = "UNKNOWN"
    case newDeviceAvailable = "NEW_DEVICE_AVAILABLE"
    case oldDeviceUnavailable = "OLD_DEVICE_UNAVAILABLE"
    case categoryChange = "CATEGORY_CHANGE"
    case override = "OVERRIDE"
    case wakeFromSleep = "WAKE_FROM_SLEEP"
    case noSuitableRouteForCategory = "NO_SUITABLE_ROUTE"
    case routeConfigurationChange = "ROUTE_CONFIGURATION_CHANGE"
}

public struct AudioRouteSignature: Equatable {
    public let inputPortType: String
    public let inputPortUID: String
    public let sampleRate: Int

    public init(inputPortType: String, inputPortUID: String, sampleRate: Int) {
        self.inputPortType = inputPortType
        self.inputPortUID = inputPortUID
        self.sampleRate = sampleRate
    }
}

public enum AudioLifecycleState: String, Equatable {
    case stopped = "STOPPED"
    case requestingPermission = "REQUESTING_PERMISSION"
    case starting = "STARTING"
    case running = "RUNNING"
    case stopping = "STOPPING"
}

public struct RouteChangeDecision: Equatable {
    public let shouldRestart: Bool
    public let reason: String

    public init(shouldRestart: Bool, reason: String) {
        self.shouldRestart = shouldRestart
        self.reason = reason
    }
}

/// Pure-Swift serialized decision logic for microphone capture lifecycle and route changes.
/// Prevents self-triggered restart loops (like the 948 AUDIO_ROUTE_CHANGE / 474 MIC_START / 474 MIC_STOP loop
/// and the build 2 1,896-event AUDIO_ROUTE_CHANGE loop observed in iPad Air 2 diagnostics).
public final class AudioCaptureStateMachine {
    public static let routeChangeReasonKey = "AVAudioSessionRouteChangeReasonKey"

    public private(set) var state: AudioLifecycleState = .stopped
    public private(set) var startIntentGeneration: Int64 = 0
    public private(set) var captureGeneration: Int64 = 0
    public private(set) var isSelfReconfiguring: Bool = false
    public private(set) var ignoreRouteChangesUntilMs: Int64 = 0
    public private(set) var lastRouteRestartMs: Int64 = -1
    public private(set) var currentSignature: AudioRouteSignature?
    public let selfReconfigureCooldownMs: Int64
    public let routeChangeDebounceMs: Int64

    public init(selfReconfigureCooldownMs: Int64 = 1_500, routeChangeDebounceMs: Int64 = 1_500) {
        self.selfReconfigureCooldownMs = max(100, selfReconfigureCooldownMs)
        self.routeChangeDebounceMs = max(100, routeChangeDebounceMs)
    }

    public static func mapRouteChangeReasonRaw(_ rawValue: UInt?) -> AudioRouteChangeKind {
        guard let rawValue = rawValue else { return .unknown }
        switch rawValue {
        case 1: return .newDeviceAvailable
        case 2: return .oldDeviceUnavailable
        case 3: return .categoryChange
        case 4: return .override
        case 6: return .wakeFromSleep
        case 7: return .noSuitableRouteForCategory
        case 8: return .routeConfigurationChange
        default: return .unknown
        }
    }

    public static func parseRouteChangeKind(from userInfo: [AnyHashable: Any]?) -> AudioRouteChangeKind {
        guard let rawAny = userInfo?[routeChangeReasonKey] else { return .unknown }
        if let rawUInt = rawAny as? UInt {
            return mapRouteChangeReasonRaw(rawUInt)
        }
        if let rawInt = rawAny as? Int, rawInt >= 0 {
            return mapRouteChangeReasonRaw(UInt(rawInt))
        }
        if let number = rawAny as? NSNumber, number.intValue >= 0 {
            return mapRouteChangeReasonRaw(number.uintValue)
        }
        return .unknown
    }

    /// Requests starting capture. Returns a generation token if permission request should proceed,
    /// or `nil` if capture is already requesting permission, starting, or running.
    public func requestStart() -> Int64? {
        switch state {
        case .stopped:
            startIntentGeneration += 1
            state = .requestingPermission
            return startIntentGeneration
        case .requestingPermission, .starting, .running, .stopping:
            return nil
        }
    }

    /// Validates an asynchronous permission callback against the current start intent.
    public func beginStarting(permissionGeneration: Int64, granted: Bool, nowMs: Int64) -> Bool {
        guard permissionGeneration == startIntentGeneration, state == .requestingPermission else {
            return false
        }
        guard granted else {
            state = .stopped
            return false
        }
        captureGeneration += 1
        state = .starting
        isSelfReconfiguring = true
        ignoreRouteChangesUntilMs = nowMs + selfReconfigureCooldownMs
        return true
    }

    /// Marks the start transition as complete with the active input route signature.
    public func markRunning(signature: AudioRouteSignature, nowMs: Int64) {
        currentSignature = signature
        state = .running
        isSelfReconfiguring = false
        ignoreRouteChangesUntilMs = nowMs + selfReconfigureCooldownMs
    }

    /// Marks a failed start so future start requests are allowed cleanly.
    public func markStartFailed(nowMs: Int64) {
        state = .stopped
        isSelfReconfiguring = false
        ignoreRouteChangesUntilMs = nowMs + selfReconfigureCooldownMs
        currentSignature = nil
    }

    /// Cancels any pending start/permission callback and marks stopping.
    /// Returns true if the audio engine was actually running or starting and needs teardown.
    public func requestStop(nowMs: Int64) -> Bool {
        startIntentGeneration += 1
        captureGeneration += 1
        let needsTeardown = (state == .running || state == .starting)
        isSelfReconfiguring = needsTeardown
        ignoreRouteChangesUntilMs = nowMs + selfReconfigureCooldownMs
        state = .stopped
        currentSignature = nil
        return needsTeardown
    }

    public func markTeardownComplete(nowMs: Int64) {
        isSelfReconfiguring = false
        ignoreRouteChangesUntilMs = nowMs + selfReconfigureCooldownMs
    }

    /// Reserves a debounced route restart for the active capture generation.
    /// Subsequent route-change notifications within `routeChangeDebounceMs` are ignored.
    public func scheduleRouteRestart(nowMs: Int64) -> Int64? {
        guard state == .running else { return nil }
        lastRouteRestartMs = nowMs
        ignoreRouteChangesUntilMs = max(ignoreRouteChangesUntilMs, nowMs + routeChangeDebounceMs)
        return captureGeneration
    }

    /// Validates a deferred route restart after the debounce window elapsed.
    /// Returns the new `captureGeneration` if still valid, or `nil` if superseded by stop/restart.
    public func beginDeferredRouteRestart(expectedGeneration: Int64, nowMs: Int64) -> Int64? {
        guard state == .running, captureGeneration == expectedGeneration else {
            return nil
        }
        captureGeneration += 1
        state = .starting
        isSelfReconfiguring = true
        lastRouteRestartMs = nowMs
        ignoreRouteChangesUntilMs = nowMs + max(selfReconfigureCooldownMs, routeChangeDebounceMs)
        return captureGeneration
    }

    /// Decides whether a route change notification genuinely requires restarting AVAudioEngine.
    public func evaluateRouteChange(
        kind: AudioRouteChangeKind,
        newSignature: AudioRouteSignature?,
        nowMs: Int64
    ) -> RouteChangeDecision {
        guard state == .running else {
            return RouteChangeDecision(shouldRestart: false, reason: "no_activo_\(state.rawValue)")
        }
        if isSelfReconfiguring {
            return RouteChangeDecision(shouldRestart: false, reason: "reconfiguracion_propia_en_curso")
        }
        if nowMs < ignoreRouteChangesUntilMs {
            return RouteChangeDecision(shouldRestart: false, reason: "ventana_enfriamiento_propia")
        }
        if lastRouteRestartMs >= 0 && (nowMs - lastRouteRestartMs) < routeChangeDebounceMs {
            return RouteChangeDecision(shouldRestart: false, reason: "debounce_ruta_1500ms")
        }

        let prevUID = currentSignature?.inputPortUID ?? ""
        let nextUID = newSignature?.inputPortUID ?? ""
        let hasPrevUID = !prevUID.isEmpty && prevUID != "none"
        let hasNextUID = !nextUID.isEmpty && nextUID != "none"
        let portUIDChanged = hasPrevUID && hasNextUID && prevUID != nextUID

        switch kind {
        case .categoryChange, .override, .routeConfigurationChange, .noSuitableRouteForCategory:
            if !portUIDChanged {
                return RouteChangeDecision(shouldRestart: false, reason: "mismo_puerto_entrada_\(kind.rawValue)")
            }
            return RouteChangeDecision(shouldRestart: true, reason: "cambio_real_port_uid_\(kind.rawValue)")

        case .oldDeviceUnavailable:
            return RouteChangeDecision(shouldRestart: true, reason: "hardware_OLD_DEVICE_UNAVAILABLE")

        case .newDeviceAvailable:
            if portUIDChanged || !hasPrevUID {
                return RouteChangeDecision(shouldRestart: true, reason: "nueva_entrada_fisica")
            }
            return RouteChangeDecision(shouldRestart: false, reason: "nuevo_dispositivo_sin_cambio_puerto_entrada")

        case .wakeFromSleep, .unknown:
            if portUIDChanged {
                return RouteChangeDecision(shouldRestart: true, reason: "cambio_real_port_uid_\(kind.rawValue)")
            }
            return RouteChangeDecision(shouldRestart: false, reason: "ignorado_sin_cambio_port_uid_\(kind.rawValue)")
        }
    }
}
