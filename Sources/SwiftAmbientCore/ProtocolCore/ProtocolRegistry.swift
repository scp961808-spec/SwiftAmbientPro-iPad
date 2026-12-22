import Foundation

public enum ProtocolEvidence: String, Codable, Equatable {
    case candidate = "CANDIDATE"
    case documented = "DOCUMENTED"
    case gattVerified = "GATT_VERIFIED"
    case physicalVerified = "PHYSICAL_VERIFIED"
}

public struct ProtocolCapabilities: Codable, Equatable {
    public let power: Bool
    public let rgb: Bool
    public let independentBrightness: Bool
    public let nativeSpeed: Bool
    public let nativeEffects: Bool
    public let notifications: Bool
    public let requiresHandshake2A: Bool
    public let minWriteGapMs: Int64
    public let safeDefaultCadenceMs: Int64

    public init(
        power: Bool,
        rgb: Bool,
        independentBrightness: Bool,
        nativeSpeed: Bool,
        nativeEffects: Bool,
        notifications: Bool,
        requiresHandshake2A: Bool,
        minWriteGapMs: Int64,
        safeDefaultCadenceMs: Int64
    ) {
        self.power = power
        self.rgb = rgb
        self.independentBrightness = independentBrightness
        self.nativeSpeed = nativeSpeed
        self.nativeEffects = nativeEffects
        self.notifications = notifications
        self.requiresHandshake2A = requiresHandshake2A
        self.minWriteGapMs = max(20, minWriteGapMs)
        self.safeDefaultCadenceMs = max(self.minWriteGapMs, safeDefaultCadenceMs)
    }
}

public struct DiscoveredGattService: Codable, Equatable {
    public let uuid: String
    public let characteristicUUIDs: [String]

    public init(uuid: String, characteristicUUIDs: [String] = []) {
        self.uuid = uuid
        self.characteristicUUIDs = characteristicUUIDs
    }
}

public protocol ProtocolEncoder {
    var id: String { get }
    var displayName: String { get }
    var version: String { get }
    var serviceUUID: String { get }
    var writeCharUUID: String { get }
    var notifyCharUUID: String? { get }
    var capabilities: ProtocolCapabilities { get }
    var sourceRef: String { get }
    var licenseNote: String { get }
    var defaultEvidence: ProtocolEvidence { get }

    func matchesName(_ name: String?) -> Bool
    func handshakeFrames(date: Date, calendar: Calendar) -> [[UInt8]]
    func encodePower(on: Bool) -> [UInt8]
    func encodeRgb(_ rgb: Rgb) -> [UInt8]
    func encodeBrightness(percent: Int) -> [UInt8]
    func encodeSpeed(percent: Int) -> [UInt8]?
    func encodeNativeEffect(effectId: Int) -> [UInt8]?
}

public extension ProtocolEncoder {
    func handshakeFrames(date: Date = Date(), calendar: Calendar = .current) -> [[UInt8]] {
        []
    }
    func encodeSpeed(percent: Int) -> [UInt8]? { nil }
    func encodeNativeEffect(effectId: Int) -> [UInt8]? { nil }
}

/// Primary documented candidate for LEDBLE-00 / LEDBLE-01 / LEDSTAGE / LEDLIGHT / LEDCAR-00.
/// Reference: chameleonbr/LED_UNION docs/protocol/ledble.md (MIT License).
public struct LedBleFfe0Profile: ProtocolEncoder {
    public let id: String
    public let displayName: String
    public let version = "1.0.0"
    public let serviceUUID = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public let writeCharUUID = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public let notifyCharUUID: String? = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public let capabilities = ProtocolCapabilities(
        power: true,
        rgb: true,
        independentBrightness: true,
        nativeSpeed: true,
        nativeEffects: true,
        notifications: true,
        requiresHandshake2A: true,
        minWriteGapMs: 50,
        safeDefaultCadenceMs: 100
    )
    public let sourceRef = "chameleonbr/LED_UNION docs/protocol/ledble.md"
    public let licenseNote = "MIT License (interoperability protocol data)"
    public let defaultEvidence: ProtocolEvidence = .candidate
    private let rgbChannelByte: UInt8

    public init(
        id: String = "ledble_ffe0_v1",
        displayName: String = "LEDBLE FFE0/FFE1 (canal FF)",
        rgbChannelByte: UInt8 = 0xFF
    ) {
        self.id = id
        self.displayName = displayName
        self.rgbChannelByte = rgbChannelByte
    }

    public func matchesName(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        return name.range(
            of: "^(LED[_ ]?BLE|LEDSTAGE|LEDLIGHT|LEDCAR-00)",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    public func handshakeFrames(date: Date = Date(), calendar: Calendar = .current) -> [[UInt8]] {
        [
            FrameUtils.buildFfe0Handshake(date: date, calendar: calendar),
            FrameUtils.buildFfe0PasswordQuery()
        ]
    }

    public func encodePower(on: Bool) -> [UInt8] {
        [0x7E, 0xFF, 0x04, on ? 0x01 : 0x00, 0x00, 0xFF, 0xFF, 0x00, 0xEF]
    }

    public func encodeRgb(_ rgb: Rgb) -> [UInt8] {
        let c = rgb.clamped()
        return [0x7E, 0xFF, 0x05, 0x03, UInt8(c.r), UInt8(c.g), UInt8(c.b), rgbChannelByte, 0xEF]
    }

    public func encodeBrightness(percent: Int) -> [UInt8] {
        let p = UInt8(max(0, min(100, percent)))
        let tail: UInt8 = (rgbChannelByte == 0x00) ? 0x00 : 0xFF
        return [0x7E, 0xFF, 0x01, p, 0x00, 0xFF, 0xFF, tail, 0xEF]
    }

    public func encodeSpeed(percent: Int) -> [UInt8]? {
        let p = UInt8(max(0, min(100, percent)))
        return [0x7E, 0xFF, 0x02, p, 0x00, 0xFF, 0xFF, 0xFF, 0xEF]
    }

    public func encodeNativeEffect(effectId: Int) -> [UInt8]? {
        let eid = UInt8(max(135, min(157, effectId)))
        return [0x7E, 0xFF, 0x03, eid, 0x03, 0xFF, 0xFF, 0xFF, 0xEF]
    }
}

/// Secondary documented candidate for LEDDMX-00/01/03 and LEDCAR-01 (`7B FF ... BF`).
public struct LedDmx7bProfile: ProtocolEncoder {
    public let id = "leddmx_7b_v1"
    public let displayName = "LEDDMX / LEDCAR-01 (7B FFE0/FFE1)"
    public let version = "1.0.0"
    public let serviceUUID = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public let writeCharUUID = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public let notifyCharUUID: String? = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public let capabilities = ProtocolCapabilities(
        power: true,
        rgb: true,
        independentBrightness: true,
        nativeSpeed: true,
        nativeEffects: true,
        notifications: true,
        requiresHandshake2A: true,
        minWriteGapMs: 50,
        safeDefaultCadenceMs: 100
    )
    public let sourceRef = "chameleonbr/LED_UNION docs/protocol/ledble.md"
    public let licenseNote = "MIT License (interoperability protocol data)"
    public let defaultEvidence: ProtocolEvidence = .candidate

    public init() {}

    public func matchesName(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        return name.range(of: "^(LEDDMX|LEDCAR)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    public func handshakeFrames(date: Date = Date(), calendar: Calendar = .current) -> [[UInt8]] {
        [
            FrameUtils.buildFfe0Handshake(date: date, calendar: calendar),
            FrameUtils.buildFfe0PasswordQuery()
        ]
    }

    public func encodePower(on: Bool) -> [UInt8] {
        [0x7B, 0x04, 0x04, on ? 0x01 : 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xBF]
    }

    public func encodeRgb(_ rgb: Rgb) -> [UInt8] {
        let c = rgb.clamped()
        return [0x7B, 0xFF, 0x07, UInt8(c.r), UInt8(c.g), UInt8(c.b), 0x00, 0xFF, 0xBF]
    }

    public func encodeBrightness(percent: Int) -> [UInt8] {
        let p = max(0, min(100, percent))
        let scaled32 = UInt8(max(0, min(32, (p * 32) / 100)))
        return [0x7B, 0xFF, 0x01, scaled32, UInt8(p), 0x00, 0xFF, 0xFF, 0xBF]
    }

    public func encodeSpeed(percent: Int) -> [UInt8]? {
        let p = UInt8(max(0, min(100, percent)))
        return [0x7B, 0xFF, 0x02, p, 0xFF, 0x00, 0xFF, 0xFF, 0xBF]
    }
}

/// Fallback documented candidate for ELK-BLEDOM / MELK controllers on FFF0/FFF3.
public struct ElkBledomFff0Profile: ProtocolEncoder {
    public let id = "elk_fff0_v1"
    public let displayName = "ELK / MELK (FFF0/FFF3)"
    public let version = "1.0.0"
    public let serviceUUID = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public let writeCharUUID = "0000FFF3-0000-1000-8000-00805F9B34FB"
    public let notifyCharUUID: String? = "0000FFF4-0000-1000-8000-00805F9B34FB"
    public let capabilities = ProtocolCapabilities(
        power: true,
        rgb: true,
        independentBrightness: true,
        nativeSpeed: false,
        nativeEffects: false,
        notifications: true,
        requiresHandshake2A: false,
        minWriteGapMs: 20,
        safeDefaultCadenceMs: 100
    )
    public let sourceRef = "ELK-BLEDOM / LightCue / LED_UNION docs"
    public let licenseNote = "Public interoperability documentation"
    public let defaultEvidence: ProtocolEvidence = .documented

    public init() {}

    public func matchesName(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        return name.range(of: "^(ELK-|MELK|XSL-|CLK-)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    public func encodePower(on: Bool) -> [UInt8] {
        [0x7E, 0x04, 0x04, on ? 0x01 : 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF]
    }

    public func encodeRgb(_ rgb: Rgb) -> [UInt8] {
        let c = rgb.clamped()
        return [0x7E, 0x00, 0x05, 0x03, UInt8(c.r), UInt8(c.g), UInt8(c.b), 0x10, 0xEF]
    }

    public func encodeBrightness(percent: Int) -> [UInt8] {
        let p = UInt8(max(0, min(100, percent)))
        return [0x7E, 0x00, 0x01, p, 0xFF, 0xFF, 0x00, 0x00, 0xEF]
    }
}

public enum ProtocolRegistry {
    public static let profiles: [ProtocolEncoder] = [
        LedBleFfe0Profile(id: "ledble_ffe0_v1", displayName: "LEDBLE FFE0/FFE1 (canal FF)", rgbChannelByte: 0xFF),
        LedBleFfe0Profile(id: "ledble_ffe0_ch0_v1", displayName: "LEDBLE FFE0/FFE1 (canal 00 / todas)", rgbChannelByte: 0x00),
        LedDmx7bProfile(),
        ElkBledomFff0Profile()
    ]

    public static func defaultProfile() -> ProtocolEncoder {
        profiles[0]
    }

    public static func byId(_ id: String?) -> ProtocolEncoder? {
        guard let id = id else { return nil }
        return profiles.first { $0.id == id }
    }

    public static func isLikelyLedDeviceName(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        return name.range(
            of: "^(LED[_ ]?BLE|LEDSTAGE|LEDLIGHT|LEDDMX|LEDCAR|LEDSMART|ELK-|MELK|XSL-|CLK-)",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// Prioritizes real GATT evidence over advertised name alone.
    public static func selectCandidate(
        deviceName: String?,
        services: [DiscoveredGattService]
    ) -> ProtocolEncoder {
        let uuids = Set(services.map { $0.uuid.lowercased() })
        let hasFfe0 = uuids.contains { $0.hasPrefix("0000ffe0") || $0 == "ffe0" }
        let hasFff0 = uuids.contains { $0.hasPrefix("0000fff0") || $0 == "fff0" }

        if hasFfe0 {
            if let name = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty,
               name.range(of: "^(LEDDMX|LEDCAR)", options: [.regularExpression, .caseInsensitive]) != nil {
                return profiles.first { $0.id == "leddmx_7b_v1" } ?? defaultProfile()
            }
            return profiles.first { $0.id == "ledble_ffe0_v1" } ?? defaultProfile()
        }
        if hasFff0 {
            return profiles.first { $0.id == "elk_fff0_v1" } ?? defaultProfile()
        }
        return profiles.first { $0.matchesName(deviceName) } ?? defaultProfile()
    }
}
