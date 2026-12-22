import Foundation

public enum AppMode: String, Codable, CaseIterable {
    case off = "OFF"
    case solid = "SOLID"
    case effect = "EFFECT"
    case music = "MUSIC"

    public var displayName: String {
        switch self {
        case .off: return "Apagado"
        case .solid: return "Color fijo"
        case .effect: return "Efecto"
        case .music: return "Música (micrófono)"
        }
    }
}

public struct AppSettings: Codable, Equatable {
    public var mode: AppMode
    public var selectedEffectId: String
    public var effectCycleSeconds: Double
    public var solidColor: Rgb
    public var brightnessPercent: Int
    public var nightModeEnabled: Bool
    public var autoReconnectEnabled: Bool
    public var preferredProfileId: String
    public var lastPeripheralMaskedId: String
    public var micInputGain: Double
    public var micNoiseGateMultiplier: Double
    public var musicFloorBrightness: Double
    public var offInSilence: Bool
    public var favorites: [Rgb]
    public var advancedDiagnosticsEnabled: Bool
    public var maxDiagnosticsBytes: Int64

    public static let `default` = AppSettings(
        mode: .solid,
        selectedEffectId: AmbientCatalog.defaultEffect.id,
        effectCycleSeconds: 48.0,
        solidColor: Rgb(255, 24, 24),
        brightnessPercent: 70,
        nightModeEnabled: false,
        autoReconnectEnabled: true,
        preferredProfileId: "ledble_ffe0_v1",
        lastPeripheralMaskedId: "—",
        micInputGain: 1.0,
        micNoiseGateMultiplier: 1.45,
        musicFloorBrightness: 0.10,
        offInSilence: false,
        favorites: [
            Rgb(255, 24, 24),
            Rgb(255, 110, 0),
            Rgb(0, 210, 175),
            Rgb(35, 110, 255),
            Rgb(130, 60, 255)
        ],
        advancedDiagnosticsEnabled: false,
        maxDiagnosticsBytes: 50 * 1024 * 1024 // 50 MB default rotation limit
    )

    public init(
        mode: AppMode,
        selectedEffectId: String,
        effectCycleSeconds: Double,
        solidColor: Rgb,
        brightnessPercent: Int,
        nightModeEnabled: Bool,
        autoReconnectEnabled: Bool,
        preferredProfileId: String,
        lastPeripheralMaskedId: String,
        micInputGain: Double,
        micNoiseGateMultiplier: Double,
        musicFloorBrightness: Double,
        offInSilence: Bool,
        favorites: [Rgb],
        advancedDiagnosticsEnabled: Bool,
        maxDiagnosticsBytes: Int64
    ) {
        self.mode = mode
        self.selectedEffectId = selectedEffectId
        self.effectCycleSeconds = max(5.0, min(3600.0, effectCycleSeconds))
        self.solidColor = solidColor.clamped()
        self.brightnessPercent = max(5, min(100, brightnessPercent))
        self.nightModeEnabled = nightModeEnabled
        self.autoReconnectEnabled = autoReconnectEnabled
        self.preferredProfileId = preferredProfileId
        self.lastPeripheralMaskedId = lastPeripheralMaskedId
        self.micInputGain = max(0.25, min(4.0, micInputGain))
        self.micNoiseGateMultiplier = max(1.0, min(4.0, micNoiseGateMultiplier))
        self.musicFloorBrightness = max(0.0, min(0.5, musicFloorBrightness))
        self.offInSilence = offInSilence
        self.favorites = favorites.map { $0.clamped() }
        self.advancedDiagnosticsEnabled = advancedDiagnosticsEnabled
        self.maxDiagnosticsBytes = max(1 * 1024 * 1024, maxDiagnosticsBytes)
    }

    public func anonymizedCopy() -> AppSettings {
        var copy = self
        copy.lastPeripheralMaskedId = FrameUtils.maskIdentifier(lastPeripheralMaskedId)
        return copy
    }
}

public final class SettingsStore {
    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(fileURL: URL) {
        self.fileURL = fileURL
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(_ settings: AppSettings) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
