import Foundation

public struct RenderedFrame: Equatable {
    public let color: Rgb
    public let logicalBrightness: Double
    public let finalRgb: Rgb
    public let phase: Double
    public let effectId: String
    public let reason: String
}

/// UI-independent ambient effects engine driven by a monotonic clock.
public final class EffectsEngine {
    private var currentEffect: AmbientEffect
    private var cycleDurationSeconds: Double
    private var phase: Double = 0.0
    private var lastTimestampSec: Double?
    private let autoBrightness = AutoBrightness()
    private var nightModeEnabled: Bool = false

    public init(effect: AmbientEffect = AmbientCatalog.defaultEffect) {
        self.currentEffect = effect
        self.cycleDurationSeconds = effect.defaultCycleSeconds
    }

    public func setEffect(_ effect: AmbientEffect, cycleSeconds: Double? = nil) {
        currentEffect = effect
        let requested = cycleSeconds ?? effect.defaultCycleSeconds
        cycleDurationSeconds = max(
            AmbientCatalog.minCycleSeconds,
            min(AmbientCatalog.maxCycleSeconds, requested)
        )
    }

    public func setCycleDuration(seconds: Double) {
        cycleDurationSeconds = max(
            AmbientCatalog.minCycleSeconds,
            min(AmbientCatalog.maxCycleSeconds, seconds.isFinite ? seconds : currentEffect.defaultCycleSeconds)
        )
    }

    public func setNightMode(_ enabled: Bool) {
        nightModeEnabled = enabled
    }

    public func reset() {
        phase = 0.0
        lastTimestampSec = nil
    }

    /// Evaluates one frame using monotonic seconds (e.g. `ProcessInfo.processInfo.systemUptime`).
    public func step(
        monotonicSeconds: Double,
        maxBrightnessPercent: Int,
        hourOfDay: Int = Calendar.current.component(.hour, from: Date())
    ) -> RenderedFrame {
        let dt: Double
        if let last = lastTimestampSec {
            dt = max(0.0, min(1.0, monotonicSeconds - last))
        } else {
            dt = 0.0
        }
        lastTimestampSec = monotonicSeconds

        phase = ColorMath.wrapPhase(phase + dt / cycleDurationSeconds)
        let (baseColor, rawEnv) = currentEffect.evaluate(phaseRaw: phase)

        let userCap = max(0.05, min(1.0, Double(maxBrightnessPercent) / 100.0))
        let isUber = currentEffect.id == "modo_uber"
        let isNight = nightModeEnabled || currentEffect.id == "calma_nocturna"
        let bounds = autoBrightness.resolveBounds(
            hourOfDay: hourOfDay,
            isNightMode: isNight,
            isUberMode: isUber,
            isMusicMode: false
        )
        let effectiveCap = min(userCap, isNight ? bounds.ceiling : userCap)
        let effectiveFloor = min(bounds.baseFloor, effectiveCap)
        let envelope = isNight ? min(rawEnv, 0.55) : rawEnv

        let level = autoBrightness.step(
            base: effectiveFloor,
            envelope: envelope,
            ceiling: effectiveCap,
            dtSeconds: dt,
            isMusicMode: false
        )
        let finalRgb = autoBrightness.compensateColor(baseColor, logicalLevel: level, ceiling: effectiveCap)

        return RenderedFrame(
            color: baseColor,
            logicalBrightness: level,
            finalRgb: finalRgb,
            phase: phase,
            effectId: currentEffect.id,
            reason: isNight ? "night_mode" : "effect_\(currentEffect.id)"
        )
    }
}
