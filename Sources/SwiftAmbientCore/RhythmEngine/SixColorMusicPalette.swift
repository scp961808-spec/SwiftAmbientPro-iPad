import Foundation

/// Exact deterministic 6-color musical palette ported from Android `SixColorMusicPalette.kt`.
/// Prioritizes bass and rhythmic instruments; never emits random uncorrelated colors.
public enum MusicEventSlot: Int, Codable, CaseIterable {
    case bassKick = 0
    case bassSustain = 1
    case lowMidRhythm = 2
    case vocalMid = 3
    case highPercussion = 4
    case silenceRest = 5

    public var label: String {
        switch self {
        case .bassKick: return "Golpe de bajo"
        case .bassSustain: return "Bajo sostenido"
        case .lowMidRhythm: return "Ritmo medio-grave"
        case .vocalMid: return "Medios / melodía"
        case .highPercussion: return "Percusión aguda"
        case .silenceRest: return "Silencio / descanso"
        }
    }
}

public struct SixColorMusicPalette: Equatable {
    public let bassKick: Rgb
    public let bassSustain: Rgb
    public let lowMidRhythm: Rgb
    public let vocalMid: Rgb
    public let highPercussion: Rgb
    public let silenceRest: Rgb

    public init(
        bassKick: Rgb = Rgb(255, 24, 24),
        bassSustain: Rgb = Rgb(255, 110, 0),
        lowMidRhythm: Rgb = Rgb(255, 185, 0),
        vocalMid: Rgb = Rgb(0, 210, 175),
        highPercussion: Rgb = Rgb(120, 150, 255),
        silenceRest: Rgb = Rgb(255, 0, 0)
    ) {
        self.bassKick = bassKick
        self.bassSustain = bassSustain
        self.lowMidRhythm = lowMidRhythm
        self.vocalMid = vocalMid
        self.highPercussion = highPercussion
        self.silenceRest = silenceRest
    }

    public func color(for slot: MusicEventSlot) -> Rgb {
        switch slot {
        case .bassKick: return bassKick.clamped()
        case .bassSustain: return bassSustain.clamped()
        case .lowMidRhythm: return lowMidRhythm.clamped()
        case .vocalMid: return vocalMid.clamped()
        case .highPercussion: return highPercussion.clamped()
        case .silenceRest: return silenceRest.clamped()
        }
    }

    /// Deterministic mapping with bass priority from normalized 3-band levels and beat flag.
    public func resolve(
        bass: Float,
        mid: Float,
        high: Float,
        beatOnset: Bool,
        isSilent: Bool
    ) -> (slot: MusicEventSlot, color: Rgb) {
        let slot: MusicEventSlot
        if isSilent {
            slot = .silenceRest
        } else if beatOnset && bass >= 0.25 {
            slot = .bassKick
        } else if bass >= 0.45 && bass >= mid * 0.85 {
            slot = .bassSustain
        } else if mid >= 0.35 && bass >= 0.20 {
            slot = .lowMidRhythm
        } else if mid >= high && mid >= 0.22 {
            slot = .vocalMid
        } else if high >= 0.25 {
            slot = .highPercussion
        } else {
            slot = .bassSustain
        }
        return (slot, color(for: slot))
    }
}
