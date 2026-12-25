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

public struct DiscoveredGattCharacteristic: Codable, Equatable {
    public let uuid: String
    public let properties: [String]

    public init(uuid: String, properties: [String] = []) {
        self.uuid = uuid
        self.properties = properties
    }

    public var canWrite: Bool {
        properties.isEmpty || properties.contains("write") || properties.contains("writeWithoutResponse")
    }

    public var canNotify: Bool {
        properties.contains("notify") || properties.contains("indicate")
    }
}

public struct DiscoveredGattService: Codable, Equatable {
    public let uuid: String
    public let characteristicUUIDs: [String]
    public let characteristics: [DiscoveredGattCharacteristic]

    public init(
        uuid: String,
        characteristicUUIDs: [String] = [],
        characteristics: [DiscoveredGattCharacteristic] = []
    ) {
        self.uuid = uuid
        if characteristics.isEmpty {
            self.characteristicUUIDs = characteristicUUIDs
            self.characteristics = characteristicUUIDs.map { DiscoveredGattCharacteristic(uuid: $0) }
        } else {
            self.characteristics = characteristics
            self.characteristicUUIDs = characteristicUUIDs.isEmpty ? characteristics.map { $0.uuid } : characteristicUUIDs
        }
    }
}

public struct ProfileSelectionResult: Codable, Equatable {
    public let profileId: String
    public let requestedProfileId: String?
    public let appliedReason: String
    public let usedFallback: Bool
    public let mismatchReason: String?
    public let compatibleProfileIds: [String]

    public init(
        profileId: String,
        requestedProfileId: String?,
        appliedReason: String,
        usedFallback: Bool,
        mismatchReason: String?,
        compatibleProfileIds: [String]
    ) {
        self.profileId = profileId
        self.requestedProfileId = requestedProfileId
        self.appliedReason = appliedReason
        self.usedFallback = usedFallback
        self.mismatchReason = mismatchReason
        self.compatibleProfileIds = compatibleProfileIds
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
    public let version = "1.0.2"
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
        displayName: String = "LEDBLE FFE0/FFE1 (7E canal FF)",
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
            of: "^(LED[-_ ]?BLE|LEDSTAGE|LEDLIGHT|LEDCAR-00|TRIONES)",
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

/// Secondary documented candidate for LEDDMX-00/01/03 and LEDCAR-01+ (`7B FF ... BF`).
/// Explicitly excludes `LEDCAR-00`, which belongs to the LEDBLE candidate family.
public struct LedDmx7bProfile: ProtocolEncoder {
    public let id = "leddmx_7b_v1"
    public let displayName = "LEDDMX / LEDCAR-01+ (7B FFE0/FFE1)"
    public let version = "1.0.2"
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
        // Exclude LEDCAR-00 explicitly so it is never misclassified as LEDDMX 7B.
        if name.range(of: "^LEDCAR-00(\\b|-)", options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }
        return name.range(
            of: "^(LEDDMX|LEDCAR-(?!00(\\b|-))[0-9]{2})",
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
    public let version = "1.0.2"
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
        LedBleFfe0Profile(id: "ledble_ffe0_v1", displayName: "LEDBLE FFE0/FFE1 (7E canal FF)", rgbChannelByte: 0xFF),
        LedBleFfe0Profile(id: "ledble_ffe0_ch0_v1", displayName: "LEDBLE FFE0/FFE1 (7E canal 00 / todas)", rgbChannelByte: 0x00),
        LedDmx7bProfile(),
        ElkBledomFff0Profile()
    ]

    public static func defaultProfile() -> ProtocolEncoder {
        profiles[0]
    }

    public static func byId(_ id: String?) -> ProtocolEncoder? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return profiles.first { $0.id == id }
    }

    public static func shortUUID(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        if upper.hasPrefix("0000") && upper.hasSuffix("-0000-1000-8000-00805F9B34FB") && upper.count == 36 {
            let start = upper.index(upper.startIndex, offsetBy: 4)
            let end = upper.index(upper.startIndex, offsetBy: 8)
            return String(upper[start..<end])
        }
        return upper
    }

    public static func uuidMatches(_ lhs: String, _ rhs: String) -> Bool {
        shortUUID(lhs) == shortUUID(rhs)
    }

    public static func isLikelyLedDeviceName(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        return name.range(
            of: "^(LED[-_ ]?BLE|LEDSTAGE|LEDLIGHT|LEDDMX|LEDCAR|LEDSMART|ELK[-_ ]?|MELK|TRIONES|QHM-|XSL-|CLK-|BLEDOM)",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    public static func isCompatible(profile: ProtocolEncoder, with services: [DiscoveredGattService]) -> Bool {
        guard let service = services.first(where: { uuidMatches($0.uuid, profile.serviceUUID) }) else {
            return false
        }
        if service.characteristics.isEmpty {
            // Only service UUIDs are known so far.
            return true
        }
        return service.characteristics.contains {
            uuidMatches($0.uuid, profile.writeCharUUID) && $0.canWrite
        }
    }

    public static func compatibleProfiles(for services: [DiscoveredGattService]) -> [ProtocolEncoder] {
        profiles.filter { isCompatible(profile: $0, with: services) }
    }

    /// Selects a protocol deterministically using:
    /// 1) Explicit `preferredProfileId` when compatible with discovered GATT services/characteristics.
    /// 2) Clear incompatibility reason when the preferred profile does not match.
    /// 3) Name-based match among compatible profiles (with `LEDCAR-00` scoped to LEDBLE).
    /// 4) First compatible profile (or default profile if no GATT services matched).
    /// Never performs protocol sweeping or claims a physical match from GATT alone.
    public static func selectProfile(
        preferredProfileId: String?,
        deviceName: String?,
        services: [DiscoveredGattService]
    ) -> ProfileSelectionResult {
        let trimmedPref = preferredProfileId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedId = (trimmedPref?.isEmpty == false) ? trimmedPref : nil
        let compatible = compatibleProfiles(for: services)
        let compatibleIds = compatible.map { $0.id }

        if let reqId = requestedId {
            guard let reqProfile = byId(reqId) else {
                let fallback = chooseBestCompatible(compatible: compatible, deviceName: deviceName)
                return ProfileSelectionResult(
                    profileId: fallback.profile.id,
                    requestedProfileId: reqId,
                    appliedReason: fallback.reason,
                    usedFallback: true,
                    mismatchReason: "El perfil solicitado '\(reqId)' no existe en el registro.",
                    compatibleProfileIds: compatibleIds
                )
            }

            if compatible.contains(where: { $0.id == reqProfile.id }) {
                return ProfileSelectionResult(
                    profileId: reqProfile.id,
                    requestedProfileId: reqId,
                    appliedReason: "preferencia_explicita_compatible",
                    usedFallback: false,
                    mismatchReason: nil,
                    compatibleProfileIds: compatibleIds
                )
            } else {
                let reqSvcShort = shortUUID(reqProfile.serviceUUID)
                let reqCharShort = shortUUID(reqProfile.writeCharUUID)
                let foundSvcs = services.map { shortUUID($0.uuid) }.joined(separator: ", ")
                let mismatch = "El perfil solicitado '\(reqId)' requiere \(reqSvcShort)/\(reqCharShort) con escritura, pero se descubrió: [\(foundSvcs.isEmpty ? "ninguno" : foundSvcs)]."
                let fallback = chooseBestCompatible(compatible: compatible, deviceName: deviceName)
                return ProfileSelectionResult(
                    profileId: fallback.profile.id,
                    requestedProfileId: reqId,
                    appliedReason: fallback.reason,
                    usedFallback: true,
                    mismatchReason: mismatch,
                    compatibleProfileIds: compatibleIds
                )
            }
        }

        let chosen = chooseBestCompatible(compatible: compatible, deviceName: deviceName)
        return ProfileSelectionResult(
            profileId: chosen.profile.id,
            requestedProfileId: nil,
            appliedReason: chosen.reason,
            usedFallback: compatible.isEmpty,
            mismatchReason: compatible.isEmpty ? "No se encontraron servicios GATT compatibles." : nil,
            compatibleProfileIds: compatibleIds
        )
    }

    private static func chooseBestCompatible(
        compatible: [ProtocolEncoder],
        deviceName: String?
    ) -> (profile: ProtocolEncoder, reason: String) {
        if !compatible.isEmpty {
            if let byName = compatible.first(where: { $0.matchesName(deviceName) }) {
                return (byName, "coincidencia_nombre_y_gatt")
            }
            return (compatible[0], "primer_perfil_compatible_gatt")
        }
        if let byName = profiles.first(where: { $0.matchesName(deviceName) }) {
            return (byName, "coincidencia_solo_nombre_sin_gatt")
        }
        return (defaultProfile(), "predeterminado_sin_coincidencia")
    }

    /// Backward-compatible convenience wrapper (no explicit preference).
    public static func selectCandidate(
        deviceName: String?,
        services: [DiscoveredGattService]
    ) -> ProtocolEncoder {
        let result = selectProfile(preferredProfileId: nil, deviceName: deviceName, services: services)
        return byId(result.profileId) ?? defaultProfile()
    }
}
