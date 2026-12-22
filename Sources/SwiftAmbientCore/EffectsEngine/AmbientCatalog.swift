import Foundation

public enum AmbientCurve: String, Codable, CaseIterable {
    case doubleSine
    case slowWave
    case softCrest
    case warmReturn
    case breathLum
    case hueLinear
    case huePastel
    case hueNight
    case sportPulse
    case loungeGold
    case nightCalm
    case cinemaFade
    case partyBeat
    case uberCalm
    case twoStage
    case gradualEnvelope
}

public struct AmbientEffect: Identifiable, Codable, Equatable {
    public let id: String
    public let number: Int
    public let name: String
    public let category: String
    public let defaultCycleSeconds: Double
    public let description: String
    public let palette: [Rgb]
    public let curve: AmbientCurve
    public let nightSafe: Bool

    public init(
        id: String,
        number: Int,
        name: String,
        category: String,
        defaultCycleSeconds: Double,
        description: String,
        palette: [Rgb],
        curve: AmbientCurve,
        nightSafe: Bool = false
    ) {
        self.id = id
        self.number = number
        self.name = name
        self.category = category
        self.defaultCycleSeconds = max(5.0, min(3600.0, defaultCycleSeconds))
        self.description = description
        self.palette = palette
        self.curve = curve
        self.nightSafe = nightSafe
    }

    /// Evaluates the effect at a wrapped phase `[0, 1)`.
    /// Always returns an envelope in `[0.22, 1.0]` so ambient cycles never cause unintended blackout.
    public func evaluate(phaseRaw: Double) -> (color: Rgb, envelope: Double) {
        let p = ColorMath.wrapPhase(phaseRaw)
        let twoPi = 2.0 * Double.pi

        let baseColor: Rgb
        switch curve {
        case .hueLinear:
            baseColor = ColorMath.hsvToRgb(hueDeg: p * 360.0, sat: 0.92, value: 1.0)
        case .huePastel:
            baseColor = ColorMath.hsvToRgb(hueDeg: p * 360.0, sat: 0.45 + 0.25 * sin(twoPi * p), value: 1.0)
        case .hueNight:
            baseColor = ColorMath.hsvToRgb(hueDeg: p * 360.0, sat: 0.80, value: 0.72 + 0.18 * cos(twoPi * p))
        case .twoStage:
            let stage = p < 0.5
                ? ColorMath.smoothstep(p * 2.0) * 0.5
                : 0.5 + ColorMath.smoothstep((p - 0.5) * 2.0) * 0.5
            baseColor = WavePalette.at(palette, phase: stage)
        default:
            baseColor = WavePalette.at(palette, phase: p)
        }

        let envRaw: Double
        switch curve {
        case .doubleSine:
            envRaw = 0.65 + 0.30 * (0.6 * sin(twoPi * p) + 0.4 * sin(2.0 * twoPi * p))
        case .slowWave:
            envRaw = 0.62 + 0.28 * sin(twoPi * p)
        case .softCrest:
            envRaw = 0.66 + 0.28 * (sin(twoPi * p) * 0.7 + cos(2.0 * twoPi * p) * 0.3)
        case .warmReturn:
            envRaw = 0.68 + 0.24 * cos(twoPi * (p - 0.35))
        case .breathLum:
            envRaw = 0.44 + 0.48 * (0.5 + 0.5 * sin(twoPi * p - Double.pi / 2.0))
        case .hueLinear:
            envRaw = 0.80 + 0.10 * sin(twoPi * p)
        case .huePastel:
            envRaw = 0.72 + 0.20 * cos(twoPi * p)
        case .hueNight:
            envRaw = 0.36 + 0.18 * sin(twoPi * p)
        case .sportPulse:
            envRaw = 0.52 + 0.42 * (0.5 + 0.5 * sin(2.0 * twoPi * p))
        case .loungeGold:
            envRaw = 0.46 + 0.16 * sin(twoPi * p)
        case .nightCalm:
            envRaw = 0.32 + 0.14 * sin(twoPi * p)
        case .cinemaFade:
            envRaw = 0.40 + 0.22 * sin(Double.pi * p)
        case .partyBeat:
            let pulse = max(0.0, sin(twoPi * p * 2.0))
            envRaw = 0.48 + 0.48 * (pulse * pulse)
        case .uberCalm:
            envRaw = 0.42 + 0.14 * cos(twoPi * p)
        case .twoStage:
            envRaw = 0.60 + 0.32 * sin(Double.pi * p)
        case .gradualEnvelope:
            envRaw = 0.48 + 0.48 * sin(Double.pi * p)
        }

        let env = max(0.22, min(1.0, envRaw))
        return (baseColor, env)
    }
}

/// Curated catalog preserving all requested ambient categories and eliminating near-duplicate effects
/// from the 60-item Android list to reduce cognitive clutter and maintenance overhead.
public enum AmbientCatalog {
    public static let minCycleSeconds: Double = 5.0
    public static let maxCycleSeconds: Double = 3600.0 // 60 minutes

    public static let effects: [AmbientEffect] = [
        AmbientEffect(
            id: "aurora_boreal",
            number: 1,
            name: "Aurora boreal",
            category: "Naturaleza",
            defaultCycleSeconds: 48,
            description: "Verde-turquesa-azul-violeta con doble seno suave",
            palette: [Rgb(0, 255, 140), Rgb(0, 215, 225), Rgb(35, 110, 255), Rgb(130, 60, 255)],
            curve: .doubleSine
        ),
        AmbientEffect(
            id: "oceano_profundo",
            number: 2,
            name: "Océano profundo",
            category: "Naturaleza",
            defaultCycleSeconds: 42,
            description: "Azul marino, cobalto y aguamarina con ondulación lenta",
            palette: [Rgb(8, 35, 120), Rgb(12, 80, 200), Rgb(20, 140, 220), Rgb(10, 52, 150)],
            curve: .slowWave
        ),
        AmbientEffect(
            id: "oceano_tropical",
            number: 3,
            name: "Océano tropical",
            category: "Naturaleza",
            defaultCycleSeconds: 38,
            description: "Turquesa y aguamarina con crestas suaves",
            palette: [Rgb(0, 205, 195), Rgb(20, 240, 210), Rgb(0, 160, 220), Rgb(0, 190, 170)],
            curve: .softCrest
        ),
        AmbientEffect(
            id: "atardecer",
            number: 4,
            name: "Atardecer",
            category: "Degradado",
            defaultCycleSeconds: 60,
            description: "Ámbar, coral y magenta con retorno cálido",
            palette: [Rgb(255, 160, 35), Rgb(255, 92, 62), Rgb(220, 52, 145), Rgb(255, 120, 48)],
            curve: .warmReturn
        ),
        AmbientEffect(
            id: "amanecer",
            number: 5,
            name: "Amanecer",
            category: "Degradado",
            defaultCycleSeconds: 55,
            description: "Violeta-rosa-dorado con envolvente gradual",
            palette: [Rgb(90, 50, 180), Rgb(235, 105, 145), Rgb(255, 190, 90), Rgb(145, 70, 165)],
            curve: .gradualEnvelope
        ),
        AmbientEffect(
            id: "respiracion_azul",
            number: 6,
            name: "Respiración azul",
            category: "Respiración",
            defaultCycleSeconds: 12,
            description: "Respiración sinusoidal azul sin apagarse",
            palette: [Rgb(24, 115, 255), Rgb(45, 155, 255), Rgb(18, 95, 235)],
            curve: .breathLum,
            nightSafe: true
        ),
        AmbientEffect(
            id: "respiracion_roja",
            number: 7,
            name: "Respiración roja",
            category: "Respiración",
            defaultCycleSeconds: 15,
            description: "Respiración roja suave para cabina nocturna",
            palette: [Rgb(245, 26, 36), Rgb(255, 52, 42), Rgb(215, 20, 32)],
            curve: .breathLum,
            nightSafe: true
        ),
        AmbientEffect(
            id: "respiracion_calida",
            number: 8,
            name: "Respiración cálida",
            category: "Respiración",
            defaultCycleSeconds: 20,
            description: "Ámbar cálido con transición respiratoria",
            palette: [Rgb(255, 165, 35), Rgb(255, 130, 25), Rgb(245, 185, 65)],
            curve: .breathLum,
            nightSafe: true
        ),
        AmbientEffect(
            id: "arcoiris_lento",
            number: 9,
            name: "Arcoíris lento",
            category: "Arcoíris",
            defaultCycleSeconds: 60,
            description: "Ciclo cromático continuo a velocidad constante",
            palette: [Rgb(255, 40, 40), Rgb(40, 255, 90), Rgb(40, 110, 255)],
            curve: .hueLinear
        ),
        AmbientEffect(
            id: "arcoiris_pastel",
            number: 10,
            name: "Arcoíris pastel",
            category: "Arcoíris",
            defaultCycleSeconds: 52,
            description: "Arcoíris suave con saturación moderada",
            palette: [Rgb(245, 150, 165), Rgb(150, 240, 195), Rgb(150, 190, 245)],
            curve: .huePastel
        ),
        AmbientEffect(
            id: "arcoiris_nocturno",
            number: 11,
            name: "Arcoíris nocturno",
            category: "Nocturno",
            defaultCycleSeconds: 90,
            description: "Ciclo cromático tenue apto para noche",
            palette: [Rgb(195, 55, 75), Rgb(40, 175, 140), Rgb(65, 95, 210)],
            curve: .hueNight,
            nightSafe: true
        ),
        AmbientEffect(
            id: "horizonte",
            number: 12,
            name: "Horizonte temporal",
            category: "Degradado",
            defaultCycleSeconds: 180,
            description: "Azul a naranja en dos etapas suaves",
            palette: [Rgb(30, 115, 240), Rgb(120, 150, 215), Rgb(255, 140, 45), Rgb(220, 95, 60)],
            curve: .twoStage
        ),
        AmbientEffect(
            id: "calma_nocturna",
            number: 13,
            name: "Nocturno",
            category: "Nocturno",
            defaultCycleSeconds: 60,
            description: "Azul tenue y ámbar, brillo moderado sin destellos",
            palette: [Rgb(42, 85, 195), Rgb(195, 125, 45), Rgb(55, 95, 175)],
            curve: .nightCalm,
            nightSafe: true
        ),
        AmbientEffect(
            id: "modo_uber",
            number: 14,
            name: "Uber discreto",
            category: "Cabina",
            defaultCycleSeconds: 120,
            description: "Blanco cálido/azul tenue discreto para pasajeros",
            palette: [Rgb(220, 200, 175), Rgb(175, 198, 225), Rgb(210, 192, 168)],
            curve: .uberCalm,
            nightSafe: true
        ),
        AmbientEffect(
            id: "lounge_dorado",
            number: 15,
            name: "Lounge",
            category: "Cabina",
            defaultCycleSeconds: 60,
            description: "Ámbar y lavanda con fundidos largos",
            palette: [Rgb(245, 175, 72), Rgb(185, 135, 220), Rgb(230, 155, 85)],
            curve: .loungeGold,
            nightSafe: true
        ),
        AmbientEffect(
            id: "rojo_deportivo",
            number: 16,
            name: "Deportivo",
            category: "Dinámico",
            defaultCycleSeconds: 24,
            description: "Carmesí y ámbar con pulsación contenida",
            palette: [Rgb(245, 22, 32), Rgb(255, 85, 20), Rgb(210, 18, 42)],
            curve: .sportPulse
        ),
        AmbientEffect(
            id: "cine",
            number: 17,
            name: "Cine",
            category: "Cabina",
            defaultCycleSeconds: 90,
            description: "Azul profundo y cian tenue de ambiente de sala",
            palette: [Rgb(14, 42, 120), Rgb(22, 78, 155), Rgb(10, 32, 95)],
            curve: .cinemaFade,
            nightSafe: true
        ),
        AmbientEffect(
            id: "fiesta",
            number: 18,
            name: "Fiesta",
            category: "Dinámico",
            defaultCycleSeconds: 10,
            description: "Transición vibrante multicolor para vehículo detenido",
            palette: [Rgb(255, 30, 90), Rgb(255, 190, 0), Rgb(0, 230, 255), Rgb(150, 45, 255)],
            curve: .partyBeat
        )
    ]

    public static func byId(_ id: String) -> AmbientEffect? {
        effects.first { $0.id == id }
    }

    public static var defaultEffect: AmbientEffect {
        effects[0]
    }
}
