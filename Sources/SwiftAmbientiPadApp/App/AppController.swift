#if canImport(SwiftUI)
import Foundation
import Combine
import SwiftAmbientCore

@MainActor
public final class AppController: ObservableObject {
    @Published public var settings: AppSettings
    @Published public var deviceProfile: DeviceProfile
    @Published public var bleState: BleConnectionState = .disconnected
    @Published public var bleDetail: String = "Desconectado"
    @Published public var micStatus: MicrophoneStatus = .stopped
    @Published public var micDetail: String = "Micrófono inactivo"
    @Published public var lastRgb: Rgb = Rgb(255, 24, 24)
    @Published public var musicSlotLabel: String = "Silencio / descanso"
    @Published public var musicBpmText: String = "—"
    @Published public var thermalLabel: String = "Normal"
    @Published public var exportStatusMessage: String = ""
    @Published public var isExporting: Bool = false
    @Published public var exportedZipURL: URL?

    public let journal: EventJournal
    public let exporter = DiagnosticExporter()
    private let settingsStore: SettingsStore
    private let bleManager: CoreBluetoothManager
    private let micManager: MicrophoneCaptureManager
    private let effectsEngine = EffectsEngine()
    private let rhythmEngine = ThreeBandMusicEngine()
    private let thermalController = ThermalController(recoveryDwellSeconds: 20.0)
    private let musicDiagnostics = MusicDiagnosticsAggregator()

    private var renderTimer: Timer?
    private var lastRenderUptime: Double = ProcessInfo.processInfo.systemUptime
    private var modeUsageSeconds: [String: Double] = [:]
    private var suspendedMusicByThermal = false

    public init() {
        let profile = DeviceProfile.detectCurrent()
        self.deviceProfile = profile

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = docs.appendingPathComponent("SwiftAmbientPro", isDirectory: true)
        self.settingsStore = SettingsStore(fileURL: appDir.appendingPathComponent("settings.json"))
        let loaded = settingsStore.load()
        self.settings = loaded

        self.journal = EventJournal(
            directoryURL: appDir.appendingPathComponent("diagnostics", isDirectory: true),
            appVersion: "1.0.1",
            buildNumber: "2",
            maxTotalBytes: loaded.maxDiagnosticsBytes
        )
        self.journal.setAdvancedDiagnostics(loaded.advancedDiagnosticsEnabled)
        self.bleManager = CoreBluetoothManager(journal: journal)
        self.micManager = MicrophoneCaptureManager(
            journal: journal,
            fftSize: profile.fftSize,
            maxPendingSlots: profile.maxPendingAudioFrames
        )

        bleManager.delegate = self
        bleManager.setAutoReconnect(loaded.autoReconnectEnabled)
        micManager.onFeatures = { [weak self] features in
            guard let self = self else { return }
            self.musicDiagnostics.recordFrame(features)
            self.rhythmEngine.observe(features)
        }
        micManager.onDroppedFrame = { [weak self] in
            self?.musicDiagnostics.recordDroppedFrame()
        }
        micManager.onStatusChange = { [weak self] status, detail in
            self?.micStatus = status
            self?.micDetail = detail
            if status == .denied || status == .failed {
                if self?.settings.mode == .music {
                    self?.setMode(.solid)
                }
            }
        }

        if let eff = AmbientCatalog.byId(loaded.selectedEffectId) {
            effectsEngine.setEffect(eff, cycleSeconds: loaded.effectCycleSeconds)
        }
        effectsEngine.setNightMode(loaded.nightModeEnabled)
        rhythmEngine.setFloorBrightness(loaded.musicFloorBrightness)
        startRenderLoop(interval: profile.renderIntervalSeconds)
        journal.log(
            component: "SYSTEM",
            severity: .info,
            code: "APP_START",
            message: "Swift Ambient Pro iPad 1.0.1 (build 2) iniciado",
            fields: [
                "profile": profile.id.rawValue,
                "machine": profile.hardwareMachine,
                "ramMB": "\(profile.physicalMemoryMB)",
                "fftSize": "\(profile.fftSize)"
            ]
        )
    }

    public func connect() { bleManager.startScanAndConnect() }
    public func disconnect() { bleManager.disconnectManually() }

    public func setMode(_ mode: AppMode) {
        settings.mode = mode
        settingsStore.save(settings)
        journal.log(component: "MODE", severity: .info, code: "MODE_CHANGE", message: mode.displayName, fields: ["mode": mode.rawValue])

        switch mode {
        case .off:
            suspendedMusicByThermal = false
            micManager.stop()
            bleManager.enqueuePower(on: false)
        case .solid:
            suspendedMusicByThermal = false
            micManager.stop()
            bleManager.enqueuePower(on: true)
            bleManager.enqueueRgb(settings.solidColor.scaled(Double(settings.brightnessPercent) / 100.0))
        case .effect:
            suspendedMusicByThermal = false
            micManager.stop()
            bleManager.enqueuePower(on: true)
        case .music:
            bleManager.enqueuePower(on: true)
            guard !thermalController.activePolicy.suspendMusicDsp else {
                suspendedMusicByThermal = true
                micManager.stop()
                journal.log(component: "THERMAL", severity: .warn, code: "THERMAL_MUSIC_BLOCKED", message: "Modo música en espera por estado térmico crítico")
                return
            }
            suspendedMusicByThermal = false
            micManager.configure(inputGain: settings.micInputGain, noiseGateMultiplier: settings.micNoiseGateMultiplier)
            micManager.start()
        }
    }

    public func selectEffect(_ effect: AmbientEffect) {
        settings.selectedEffectId = effect.id
        settings.effectCycleSeconds = effect.defaultCycleSeconds
        effectsEngine.setEffect(effect, cycleSeconds: effect.defaultCycleSeconds)
        settingsStore.save(settings)
        setMode(.effect)
    }

    public func updateSolidColor(_ rgb: Rgb) {
        settings.solidColor = rgb.clamped()
        lastRgb = settings.solidColor
        settingsStore.save(settings)
        if settings.mode != .off {
            bleManager.enqueueRgb(settings.solidColor.scaled(Double(settings.brightnessPercent) / 100.0))
        }
    }

    public func updateBrightness(_ percent: Int) {
        settings.brightnessPercent = max(5, min(100, percent))
        settingsStore.save(settings)
        if bleState == .ready { bleManager.enqueueBrightness(percent: settings.brightnessPercent) }
    }

    public func updateCycleSeconds(_ seconds: Double) {
        settings.effectCycleSeconds = max(5.0, min(3600.0, seconds))
        effectsEngine.setCycleDuration(seconds: settings.effectCycleSeconds)
        settingsStore.save(settings)
    }

    public func toggleNightMode(_ enabled: Bool) {
        settings.nightModeEnabled = enabled
        effectsEngine.setNightMode(enabled)
        settingsStore.save(settings)
    }

    public func toggleAdvancedDiagnostics(_ enabled: Bool) {
        settings.advancedDiagnosticsEnabled = enabled
        journal.setAdvancedDiagnostics(enabled)
        settingsStore.save(settings)
    }

    public func updateMicCalibration(gain: Double, gate: Double) {
        settings.micInputGain = gain
        settings.micNoiseGateMultiplier = gate
        micManager.configure(inputGain: gain, noiseGateMultiplier: gate)
        settingsStore.save(settings)
    }

    public func sendManualTest(rgb: Rgb, brightness: Int) {
        settings.mode = .solid
        settings.solidColor = rgb
        settings.brightnessPercent = brightness
        lastRgb = rgb
        bleManager.enqueuePower(on: true)
        bleManager.enqueueBrightness(percent: brightness)
        bleManager.enqueueRgb(rgb.scaled(Double(brightness) / 100.0))
    }

    public func confirmPhysicalOutputManually(label: String) {
        bleManager.recordManualPhysicalConfirmation(note: "Usuario confirmó visualmente: \(label) (\(lastRgb.hexString))")
    }

    public func exportDiagnostics(onlyLastSession: Bool = false) {
        guard !isExporting else { return }
        isExporting = true
        exportStatusMessage = "Exportando por streaming (64 KB)..."
        let currentSettings = settings
        let bleTel = bleManager.telemetrySnapshot()
        let bleLat = bleManager.latencySnapshot()
        let audioLat = micManager.latencySnapshot()
        let usage = modeUsageSeconds
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let exportDir = docs.appendingPathComponent("Exports", isDirectory: true)
        let device = DeviceBuildInfo(
            appVersion: "1.0.1",
            buildNumber: "2",
            deviceModel: "\(deviceProfile.displayName) [\(deviceProfile.hardwareMachine)]",
            osVersion: deviceProfile.osVersion,
            functionalState: bleState.rawValue
        )

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            do {
                let result = try self.exporter.export(
                    journal: self.journal,
                    settings: currentSettings,
                    deviceBuild: device,
                    bleTelemetry: bleTel,
                    bleLatency: bleLat,
                    audioLatency: audioLat,
                    modeUsageSeconds: usage,
                    outputDirectory: exportDir,
                    onlyLastSession: onlyLastSession
                )
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.exportedZipURL = result.zipURL
                    self.exportStatusMessage = "Exportado: \(result.eventCount) eventos (\(result.byteSize / 1024) KB)"
                }
            } catch {
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.exportStatusMessage = error.localizedDescription
                }
            }
        }
    }

    public func clearDiagnostics() {
        journal.clearAllLogs()
        exportStatusMessage = "Registros borrados manualmente."
    }

    public func onAppWillTerminate() {
        micManager.stop()
        renderTimer?.invalidate()
        journal.markCleanShutdown()
    }

    private func startRenderLoop(interval: TimeInterval) {
        renderTimer?.invalidate()
        renderTimer = Timer.scheduledTimer(withTimeInterval: max(0.08, interval), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.renderTick() }
        }
    }

    private func renderTick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.01, min(0.5, now - lastRenderUptime))
        lastRenderUptime = now
        modeUsageSeconds[settings.mode.rawValue, default: 0] += dt

        let reported = mapThermal(ProcessInfo.processInfo.thermalState)
        let (policy, thermalChanged) = thermalController.update(reportedLevel: reported, monotonicSeconds: now)
        thermalLabel = policy.level.displayName

        if thermalChanged {
            journal.log(
                component: "THERMAL",
                severity: policy.level >= .serious ? .warn : .info,
                code: "THERMAL_PROFILE_CHANGE",
                message: "Estado térmico activo: \(policy.level.displayName)",
                fields: ["suspendMusicDsp": "\(policy.suspendMusicDsp)", "renderMult": "\(policy.renderIntervalMultiplier)"]
            )
            startRenderLoop(interval: deviceProfile.renderIntervalSeconds * policy.renderIntervalMultiplier)

            if policy.suspendMusicDsp && settings.mode == .music {
                suspendedMusicByThermal = true
                micManager.stop()
                if bleState == .ready {
                    bleManager.enqueueRgb(settings.solidColor.scaled(min(0.35, Double(settings.brightnessPercent) / 100.0)))
                }
            } else if !policy.suspendMusicDsp && suspendedMusicByThermal && settings.mode == .music {
                suspendedMusicByThermal = false
                micManager.start()
            }
        }

        if let summary = musicDiagnostics.drainIfReady(
            nowSeconds: now,
            intervalSeconds: deviceProfile.diagnosticSummaryIntervalSeconds * Double(policy.telemetryThrottleFactor)
        ) {
            journal.log(
                component: "MUSIC_DIAG",
                severity: .info,
                code: "MUSIC_SUMMARY",
                message: "Resumen agregado de audio/ritmo (sin PCM)",
                fields: [
                    "frames": "\(summary.framesAnalyzed)",
                    "dropped": "\(summary.framesDropped)",
                    "bass": String(format: "%.3f", summary.avgBass),
                    "mid": String(format: "%.3f", summary.avgMid),
                    "high": String(format: "%.3f", summary.avgHigh),
                    "noise": String(format: "%.4f", summary.avgNoiseFloor),
                    "bpm": summary.avgBpm.map { String(format: "%.1f", $0) } ?? "none",
                    "kicks": "\(summary.bassKicksDetected)",
                    "transients": "\(summary.transientsDetected)",
                    "color": summary.lastColorHex,
                    "reason": summary.lastChangeReason
                ]
            )
        }

        guard bleState == .ready else { return }

        switch settings.mode {
        case .effect:
            let frame = effectsEngine.step(monotonicSeconds: now, maxBrightnessPercent: settings.brightnessPercent)
            lastRgb = frame.finalRgb
            bleManager.enqueueRgb(frame.finalRgb)
        case .music where !policy.suspendMusicDsp:
            let cap = Double(settings.brightnessPercent) / 100.0
            let out = rhythmEngine.render(
                nowMs: Int64(now * 1000.0),
                dtSeconds: dt,
                maxBrightness: settings.nightModeEnabled ? min(0.34, cap) : cap
            )
            lastRgb = out.rgb
            musicSlotLabel = out.state.slot.label
            musicBpmText = out.state.bpm.map { "\(Int($0.rounded())) BPM" } ?? "—"
            musicDiagnostics.recordDecision(slot: out.state.slot, color: out.rgb, reason: out.state.decisionReason)
            bleManager.enqueueRgb(out.rgb, isBeat: out.state.slot == .bassKick)
        case .solid, .off, .music:
            break
        }
    }

    private func mapThermal(_ state: ProcessInfo.ThermalState) -> ThermalLevel {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }
}

extension AppController: CoreBluetoothManagerDelegate {
    nonisolated public func bleManager(_ manager: CoreBluetoothManager, didChangeState state: BleConnectionState, detail: String) {
        Task { @MainActor in
            self.bleState = state
            self.bleDetail = detail
        }
    }

    nonisolated public func bleManager(_ manager: CoreBluetoothManager, didDiscoverPeripheralName name: String, maskedId: String, rssi: Int) {
        Task { @MainActor in
            self.settings.lastPeripheralMaskedId = maskedId
            self.bleDetail = "Encontrado: \(name) (\(rssi) dBm)"
        }
    }

    nonisolated public func bleManager(_ manager: CoreBluetoothManager, didConfirmWrite commandId: UInt64, latencyMs: Int64) {}
}
#endif
