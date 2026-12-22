import Foundation

public enum ThermalLevel: Int, Codable, Comparable, CaseIterable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .nominal: return "Normal"
        case .fair: return "Moderado"
        case .serious: return "Grave"
        case .critical: return "Crítico"
        }
    }
}

public struct ThermalPolicy: Equatable {
    public let level: ThermalLevel
    public let renderIntervalMultiplier: Double
    public let uiRefreshMultiplier: Double
    public let telemetryThrottleFactor: Int
    public let reduceSecondaryTasks: Bool
    public let suspendMusicDsp: Bool

    public static func forLevel(_ level: ThermalLevel) -> ThermalPolicy {
        switch level {
        case .nominal:
            return ThermalPolicy(
                level: .nominal,
                renderIntervalMultiplier: 1.0,
                uiRefreshMultiplier: 1.0,
                telemetryThrottleFactor: 1,
                reduceSecondaryTasks: false,
                suspendMusicDsp: false
            )
        case .fair:
            return ThermalPolicy(
                level: .fair,
                renderIntervalMultiplier: 1.25,
                uiRefreshMultiplier: 1.5,
                telemetryThrottleFactor: 2,
                reduceSecondaryTasks: true,
                suspendMusicDsp: false
            )
        case .serious:
            return ThermalPolicy(
                level: .serious,
                renderIntervalMultiplier: 2.5,
                uiRefreshMultiplier: 3.0,
                telemetryThrottleFactor: 4,
                reduceSecondaryTasks: true,
                suspendMusicDsp: false
            )
        case .critical:
            return ThermalPolicy(
                level: .critical,
                renderIntervalMultiplier: 4.0,
                uiRefreshMultiplier: 4.0,
                telemetryThrottleFactor: 8,
                reduceSecondaryTasks: true,
                suspendMusicDsp: true
            )
        }
    }
}

/// Active thermal protection controller with progressive recovery and dwell hysteresis.
/// - Escalates immediately when temperature worsens.
/// - Recovers only ONE step at a time after `recoveryDwellSeconds` to prevent profile oscillation.
public final class ThermalController {
    public private(set) var activeLevel: ThermalLevel = .nominal
    public private(set) var activePolicy: ThermalPolicy = .forLevel(.nominal)
    public let recoveryDwellSeconds: Double

    private var lastLevelChangeSeconds: Double = 0
    private var lowerCandidateStartSeconds: Double?

    public init(recoveryDwellSeconds: Double = 20.0) {
        self.recoveryDwellSeconds = max(1.0, recoveryDwellSeconds)
    }

    /// Evaluates the system's reported thermal level and returns `(policy, changed)`.
    @discardableResult
    public func update(reportedLevel: ThermalLevel, monotonicSeconds: Double) -> (policy: ThermalPolicy, changed: Bool) {
        if reportedLevel > activeLevel {
            // Escalate immediately for hardware safety
            activeLevel = reportedLevel
            activePolicy = .forLevel(activeLevel)
            lastLevelChangeSeconds = monotonicSeconds
            lowerCandidateStartSeconds = nil
            return (activePolicy, true)
        }

        if reportedLevel < activeLevel {
            if let start = lowerCandidateStartSeconds {
                if (monotonicSeconds - start) >= recoveryDwellSeconds {
                    // Recover progressively by exactly ONE step
                    let nextRaw = max(reportedLevel.rawValue, activeLevel.rawValue - 1)
                    activeLevel = ThermalLevel(rawValue: nextRaw) ?? .nominal
                    activePolicy = .forLevel(activeLevel)
                    lastLevelChangeSeconds = monotonicSeconds
                    lowerCandidateStartSeconds = (activeLevel > reportedLevel) ? monotonicSeconds : nil
                    return (activePolicy, true)
                }
            } else {
                lowerCandidateStartSeconds = monotonicSeconds
            }
            return (activePolicy, false)
        }

        lowerCandidateStartSeconds = nil
        return (activePolicy, false)
    }
}
