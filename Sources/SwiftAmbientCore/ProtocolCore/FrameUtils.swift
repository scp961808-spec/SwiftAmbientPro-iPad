import Foundation

public enum FrameUtils {
    /// Formats bytes as uppercase space-separated hex (e.g. "7E FF 05 03 FF 00 00 FF EF").
    public static func toHexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// Masks a MAC or BLE identifier so no full hardware address is stored in diagnostics.
    public static func maskIdentifier(_ raw: String?) -> String {
        guard let raw = raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "—"
        }
        let parts = raw.split(separator: ":")
        if parts.count == 6 {
            return "XX:XX:XX:\(parts[3]):\(parts[4]):\(parts[5])"
        }
        let cleaned = raw.replacingOccurrences(of: "-", with: "")
        return "****" + String(cleaned.suffix(4))
    }

    /// Builds the documented LED+LAMP 4.3.5 handshake frame for FFE0 controllers:
    /// `2A 02 <p0> <p1> <p2> <p3> <tb> <min> AF`
    /// where `tb = (weekIndex << 5) | hour24`, `weekIndex` in `{Sun:7, Mon:1..Sat:6}`.
    public static func buildFfe0Handshake(
        date: Date = Date(),
        calendar: Calendar = .current,
        password: [UInt8] = [0xA1, 0x23, 0x45, 0x67]
    ) -> [UInt8] {
        let dow = calendar.component(.weekday, from: date) // 1=Sun..7=Sat
        let weekIndex = (dow == 1) ? 7 : (dow - 1)
        let hour24 = calendar.component(.hour, from: date) & 0x1F
        let minute = calendar.component(.minute, from: date) & 0xFF
        let tb = UInt8(((weekIndex << 5) | hour24) & 0xFF)
        let p0 = password.count > 0 ? password[0] : 0xA1
        let p1 = password.count > 1 ? password[1] : 0x23
        let p2 = password.count > 2 ? password[2] : 0x45
        let p3 = password.count > 3 ? password[3] : 0x67
        return [0x2A, 0x02, p0, p1, p2, p3, tb, UInt8(minute), 0xAF]
    }

    /// Password status query frame observed in capture: enables reply notifications on FFE1.
    public static func buildFfe0PasswordQuery() -> [UInt8] {
        [0x2A, 0x05, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xAF]
    }
}
