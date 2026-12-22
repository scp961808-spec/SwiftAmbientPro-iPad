import Foundation

public enum HardwareProfileId: String, Codable, Equatable {
    case a8x = "A8X"
    case a12 = "A12"
}

/// Hardware performance profile strictly bounded by the physical LEDBLE controller limits.
/// Higher CPU/RAM NEVER unlocks unsupported LED features or writes faster than 50 ms.
public struct DeviceProfile: Codable, Equatable {
    public let id: HardwareProfileId
    public let displayName: String
    public let hardwareMachine: String
    public let osVersion: String
    public let physicalMemoryMB: Int64
    public let fftSize: Int
    public let maxPendingAudioFrames: Int
    public let renderIntervalSeconds: Double
    public let uiRefreshIntervalSeconds: Double
    public let diagnosticSummaryIntervalSeconds: Double
    /// Physical hardware limits shared by ALL device profiles
    public let bleMinWriteGapMs: Int64
    public let bleDefaultCadenceMs: Int64

    public static func makeA8X(machine: String, osVersion: String, physicalMemoryMB: Int64) -> DeviceProfile {
        DeviceProfile(
            id: .a8x,
            displayName: "A8X (iPad Air 2 — optimizado)",
            hardwareMachine: machine,
            osVersion: osVersion,
            physicalMemoryMB: physicalMemoryMB,
            fftSize: 1024,
            maxPendingAudioFrames: 2,
            renderIntervalSeconds: 0.12,
            uiRefreshIntervalSeconds: 0.20,
            diagnosticSummaryIntervalSeconds: 15.0,
            bleMinWriteGapMs: 50,
            bleDefaultCadenceMs: 100
        )
    }

    public static func makeA12(machine: String, osVersion: String, physicalMemoryMB: Int64) -> DeviceProfile {
        DeviceProfile(
            id: .a12,
            displayName: "A12 (iPad Air 3 — DSP avanzado)",
            hardwareMachine: machine,
            osVersion: osVersion,
            physicalMemoryMB: physicalMemoryMB,
            fftSize: 2048,
            maxPendingAudioFrames: 3,
            renderIntervalSeconds: 0.08,
            uiRefreshIntervalSeconds: 0.10,
            diagnosticSummaryIntervalSeconds: 10.0,
            bleMinWriteGapMs: 50,      // Physical LEDBLE invariant preserved
            bleDefaultCadenceMs: 100   // Physical LEDBLE invariant preserved
        )
    }

    /// Detects the active device profile cleanly using hw.machine and physical RAM.
    public static func detectCurrent() -> DeviceProfile {
        let machine = readHardwareMachine()
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let ramMB = Int64(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        return selectProfile(machine: machine, osVersion: osVer, physicalMemoryMB: ramMB)
    }

    public static func selectProfile(machine: String, osVersion: String, physicalMemoryMB: Int64) -> DeviceProfile {
        // iPad Air 3 (A12): iPad11,3 (Wi-Fi), iPad11,4 (Cellular)
        if machine == "iPad11,3" || machine == "iPad11,4" || physicalMemoryMB >= 2800 && !machine.hasPrefix("iPad5,") {
            return .makeA12(machine: machine, osVersion: osVersion, physicalMemoryMB: physicalMemoryMB)
        }
        // iPad Air 2 (A8X): iPad5,3 (Wi-Fi), iPad5,4 (Cellular) or conservative default
        return .makeA8X(machine: machine, osVersion: osVersion, physicalMemoryMB: physicalMemoryMB)
    }

    public static func readHardwareMachine() -> String {
        #if os(iOS) || os(macOS)
        var size: Int = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var machine = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        return String(cString: machine)
        #else
        return "linux-test-host"
        #endif
    }
}
