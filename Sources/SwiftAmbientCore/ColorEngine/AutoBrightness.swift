import Foundation

public struct BrightnessBounds: Equatable {
    public let baseFloor: Double
    public let ceiling: Double
    public let reason: String

    public init(baseFloor: Double, ceiling: Double, reason: String) {
        self.ceiling = ceiling.isFinite ? max(0.0, min(1.0, ceiling)) : 0.34
        self.baseFloor = baseFloor.isFinite ? max(0.0, min(self.ceiling, baseFloor)) : 0.14
        self.reason = reason
    }
}

/// Single logical brightness scale in [0.0, 1.0].
/// Prevents double scaling, blackouts between beats, and glare at night.
public final class AutoBrightness {
    private var value: Double

    public init(initial: Double = 0.34) {
        self.value = Self.clampUnit(initial)
    }

    public var current: Double { value }

    @discardableResult
    public func step(
        base: Double,
        envelope: Double,
        ceiling: Double,
        dtSeconds: Double,
        isMusicMode: Bool = false
    ) -> Double {
        let cap = Self.clampUnit(ceiling)
        let floorLevel = min(Self.clampUnit(base), cap)
        let env = Self.clampUnit(envelope)
        let target = floorLevel + (cap - floorLevel) * env
        let dt = dtSeconds.isFinite ? max(0.0, min(1.0, dtSeconds)) : 0.0
        let tau: Double
        if isMusicMode {
            tau = target > value ? 0.035 : 0.22
        } else {
            tau = target > value ? 0.12 : 0.60
        }
        if dt == 0.0 {
            value = max(floorLevel, min(cap, target))
        } else {
            value = max(floorLevel, min(cap, value + (target - value) * (1.0 - exp(-dt / tau))))
        }
        return value
    }

    /// Perceptual compensation for dark saturated colors without raising safety ceiling.
    public func compensateColor(_ rgb: Rgb, logicalLevel: Double, ceiling: Double) -> Rgb {
        let cap = Self.clampUnit(ceiling)
        let lvl = min(Self.clampUnit(logicalLevel), cap)
        let lum = (0.2126 * Double(rgb.r) + 0.7152 * Double(rgb.g) + 0.0722 * Double(rgb.b)) / 255.0
        let darkLift = lum < 0.35 ? (1.0 + (0.35 - lum) * 0.55) : 1.0
        let boosted = min(lvl * darkLift, cap)
        let gamma = pow(max(0.0, boosted), 0.85)
        return rgb.scaled(max(0.0, min(cap, gamma)))
    }

    /// Conservative schedule-based bounds (iPad Air 2 does not expose raw ambient lux API on iPadOS 15).
    public func resolveBounds(
        hourOfDay: Int = Calendar.current.component(.hour, from: Date()),
        isNightMode: Bool = false,
        isUberMode: Bool = false,
        isMusicMode: Bool = false
    ) -> BrightnessBounds {
        if isNightMode {
            return BrightnessBounds(
                baseFloor: 0.18,
                ceiling: 0.34,
                reason: "Modo nocturno antideslumbramiento"
            )
        }
        if isUberMode {
            return BrightnessBounds(
                baseFloor: 0.22,
                ceiling: 0.42,
                reason: "Modo Uber discreto"
            )
        }
        let base: Double
        let ceil: Double
        let reason: String
        switch hourOfDay {
        case 7...17:
            (base, ceil, reason) = (0.50, 0.92, "Perfil diurno (horario local)")
        case 18...20:
            (base, ceil, reason) = (0.28, 0.62, "Perfil atardecer (horario local)")
        default:
            (base, ceil, reason) = (0.14, 0.38, "Perfil nocturno (horario local)")
        }
        return BrightnessBounds(
            baseFloor: base,
            ceiling: ceil,
            reason: isMusicMode ? "\(reason) • música" : reason
        )
    }

    private static func clampUnit(_ x: Double) -> Double {
        x.isFinite ? max(0.0, min(1.0, x)) : 0.0
    }
}
