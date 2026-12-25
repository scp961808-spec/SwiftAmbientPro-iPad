#if canImport(AVFoundation)
import Foundation
import AVFoundation
import SwiftAmbientCore

public enum MicrophoneStatus: String {
    case stopped = "Detenido"
    case requestingPermission = "Solicitando permiso"
    case denied = "Permiso denegado"
    case starting = "Iniciando"
    case running = "Activo (micrófono)"
    case noSamples = "Activo (sin muestras DSP)"
    case interrupted = "Interrumpido"
    case failed = "Error de captura"
}

/// Exclusive microphone-only AVAudioEngine capture manager (v1.0.2 build 4).
/// - Serialized lifecycle on `audioControlQueue` via `AudioCaptureStateMachine`.
/// - Eliminates `AUDIO_ROUTE_CHANGE` restart loops by ignoring non-physical changes
///   (`.categoryChange`, `.override`, `.routeConfigurationChange`, `.noSuitableRouteForCategory`)
///   when `currentRoute.inputs.first?.uid` has not changed, with a 1.5 s debounce and generation checks.
/// - Configures `AVAudioSession` once before `engine.prepare()` / `engine.start()`, never inside route callbacks.
/// - Guarantees full `fftSize` (1024-pt on A8X) windows reach `DspPipeline`.
public final class MicrophoneCaptureManager {
    public var onFeatures: ((AudioFrameFeatures) -> Void)?
    public var onDroppedFrame: (() -> Void)?
    public var onStatusChange: ((MicrophoneStatus, String) -> Void)?

    private let engine = AVAudioEngine()
    private let audioControlQueue = DispatchQueue(label: "com.swiftambientpro.ipad.audioControl", qos: .userInitiated)
    private let dspQueue = DispatchQueue(label: "com.swiftambientpro.ipad.dsp", qos: .userInteractive)
    private let lifecycle = AudioCaptureStateMachine(selfReconfigureCooldownMs: 1_500, routeChangeDebounceMs: 1_500)
    private let journal: EventJournal
    private let dsp: DspPipeline
    private let fftSize: Int
    private let maxSlots: Int

    // Pre-allocated reusable frame pool & staging accumulator for exact fftSize windows
    private let poolLock = NSLock()
    private var slotBuffers: [[Float]]
    private var freeSlots: [Int]
    private var pendingSlots: [(index: Int, count: Int, timestampMs: Int64, generation: Int64)] = []
    private var stagingSamples: [Float]
    private var stagingFillCount: Int = 0
    private var activeGeneration: Int64 = 0
    private var samplesDeliveredForGeneration: Int64 = 0
    private var isAudioSessionConfigured = false
    private var wasRunningBeforeInterruption = false
    private var sampleWatchdogTimer: DispatchSourceTimer?
    private var pendingRouteRestartWorkItem: DispatchWorkItem?
    public private(set) var droppedFramesCount: Int64 = 0
    public private(set) var activeInputDescription: String = "—"

    private var latencySamples: [Double] = []
    private let latencyLock = NSLock()

    public init(journal: EventJournal, fftSize: Int = 1024, maxPendingSlots: Int = 2) {
        self.journal = journal
        let validFftSize = (fftSize == 2048) ? 2048 : 1024
        self.fftSize = validFftSize
        self.maxSlots = max(2, min(4, maxPendingSlots))
        self.dsp = DspPipeline(sampleRate: 44_100, fftSize: validFftSize, highPassForCarMic: true)
        self.slotBuffers = (0..<self.maxSlots).map { _ in [Float](repeating: 0, count: validFftSize) }
        self.freeSlots = Array(0..<self.maxSlots)
        self.stagingSamples = [Float](repeating: 0, count: validFftSize)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        pendingRouteRestartWorkItem?.cancel()
        sampleWatchdogTimer?.cancel()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    public func configure(inputGain: Double, noiseGateMultiplier: Double) {
        dspQueue.async {
            self.dsp.configure(inputGain: inputGain, noiseGateMultiplier: noiseGateMultiplier)
        }
    }

    public func start() {
        audioControlQueue.async { [weak self] in
            guard let self = self else { return }
            guard let permGen = self.lifecycle.requestStart() else {
                self.journal.log(
                    component: "AUDIO",
                    severity: .info,
                    code: "MIC_START_IGNORED_DUPLICATE",
                    message: "Inicio ignorado porque la captura ya está en estado \(self.lifecycle.state.rawValue)"
                )
                return
            }

            self.updateStatus(.requestingPermission, detail: "Verificando permiso de micrófono")
            let session = AVAudioSession.sharedInstance()
            session.requestRecordPermission { [weak self] granted in
                guard let self = self else { return }
                self.audioControlQueue.async {
                    guard self.lifecycle.beginStarting(permissionGeneration: permGen, granted: granted, nowMs: Self.nowMs()) else {
                        if !granted && self.lifecycle.startIntentGeneration == permGen {
                            self.updateStatus(.denied, detail: "Activa el permiso de micrófono en Ajustes de iPadOS")
                            self.journal.log(component: "AUDIO", severity: .warn, code: "MIC_PERMISSION_DENIED", message: "Permiso de micrófono denegado")
                        } else {
                            self.journal.log(component: "AUDIO", severity: .info, code: "MIC_STALE_PERMISSION_IGNORED", message: "Callback de permiso tardío ignorado tras stop()")
                        }
                        return
                    }
                    self.beginEngineCaptureOnControlQueue()
                }
            }
        }
    }

    public func stop() {
        audioControlQueue.async { [weak self] in
            self?.stopOnControlQueue(reason: "solicitud_stop")
        }
    }

    public func latencySnapshot() -> LatencyStats {
        latencyLock.lock(); defer { latencyLock.unlock() }
        let sorted = latencySamples.sorted()
        guard !sorted.isEmpty else {
            return LatencyStats(sampleCount: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, unit: "ms", note: "Sin muestras DSP todavía")
        }
        func pct(_ p: Double) -> Double {
            sorted[max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded())))]
        }
        return LatencyStats(
            sampleCount: sorted.count,
            p50Ms: pct(0.50),
            p95Ms: pct(0.95),
            p99Ms: pct(0.99),
            unit: "ms",
            note: "Latencia FFT + bandas por frame en Accelerate/vDSP (\(fftSize) pts)"
        )
    }

    private func stopOnControlQueue(reason: String) {
        pendingRouteRestartWorkItem?.cancel()
        pendingRouteRestartWorkItem = nil
        sampleWatchdogTimer?.cancel()
        sampleWatchdogTimer = nil
        let needsTeardown = lifecycle.requestStop(nowMs: Self.nowMs())

        poolLock.lock()
        activeGeneration = lifecycle.captureGeneration
        samplesDeliveredForGeneration = 0
        stagingFillCount = 0
        for item in pendingSlots { freeSlots.append(item.index) }
        pendingSlots.removeAll()
        poolLock.unlock()

        if needsTeardown {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isAudioSessionConfigured = false
            lifecycle.markTeardownComplete(nowMs: Self.nowMs())
            journal.log(
                component: "AUDIO",
                severity: .info,
                code: "MIC_STOP",
                message: "Captura detenida y cola cancelada",
                fields: ["reason": reason, "generation": "\(lifecycle.captureGeneration)"]
            )
        }
        activeInputDescription = "—"
        updateStatus(.stopped, detail: "Micrófono inactivo")
    }

    private func beginEngineCaptureOnControlQueue(configureSession: Bool = true) {
        updateStatus(.starting, detail: "Configurando micrófono integrado...")
        let session = AVAudioSession.sharedInstance()
        if configureSession && !isAudioSessionConfigured {
            do {
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetooth])
                if session.preferredInput?.portType != .builtInMic,
                   let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtInMic)
                }
                try session.setActive(true)
                isAudioSessionConfigured = true
            } catch {
                isAudioSessionConfigured = false
                lifecycle.markStartFailed(nowMs: Self.nowMs())
                updateStatus(.failed, detail: "No se pudo configurar AVAudioSession")
                journal.log(
                    component: "AUDIO",
                    severity: .error,
                    code: "AUDIO_SESSION_ERROR",
                    message: error.localizedDescription,
                    fields: ["cause": (error as NSError).domain + "(\((error as NSError).code))"]
                )
                return
            }
        }

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
            lifecycle.markStartFailed(nowMs: Self.nowMs())
            updateStatus(.failed, detail: "Frecuencia de muestreo inválida")
            journal.log(component: "AUDIO", severity: .error, code: "AUDIO_INVALID_SAMPLE_RATE", message: "outputFormat sampleRate <= 0 o channelCount == 0")
            return
        }
        let tapFormat: AVAudioFormat
        if hwFormat.commonFormat == .pcmFormatFloat32 {
            tapFormat = hwFormat
        } else if let floatFormat = AVAudioFormat(standardFormatWithSampleRate: hwFormat.sampleRate, channels: max(1, hwFormat.channelCount)) {
            tapFormat = floatFormat
        } else {
            tapFormat = hwFormat
        }

        let gen = lifecycle.captureGeneration
        poolLock.lock()
        activeGeneration = gen
        samplesDeliveredForGeneration = 0
        stagingFillCount = 0
        for item in pendingSlots { freeSlots.append(item.index) }
        pendingSlots.removeAll()
        poolLock.unlock()

        dspQueue.async {
            self.dsp.configure(sampleRate: tapFormat.sampleRate, highPassForCarMic: true)
            self.dsp.resetAnalysis()
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize), format: tapFormat) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer, generation: gen)
        }

        do {
            engine.prepare()
            try engine.start()
            let signature = currentRouteSignature(session: session, sampleRate: Int(tapFormat.sampleRate))
            activeInputDescription = "\(signature.inputPortType) (\(signature.sampleRate) Hz)"
            lifecycle.markRunning(signature: signature, nowMs: Self.nowMs())
            updateStatus(.running, detail: "Esperando muestras DSP en \(activeInputDescription)...")
            journal.log(
                component: "AUDIO",
                severity: .info,
                code: "MIC_START",
                message: "AVAudioEngine iniciado",
                fields: [
                    "sampleRate": "\(signature.sampleRate)",
                    "fftSize": "\(fftSize)",
                    "inputPort": signature.inputPortType,
                    "inputPortUID": signature.inputPortUID,
                    "generation": "\(gen)",
                    "sessionReconfigured": "\(configureSession)"
                ]
            )
            armSampleWatchdogOnControlQueue(generation: gen, sampleRate: signature.sampleRate)
        } catch {
            lifecycle.markStartFailed(nowMs: Self.nowMs())
            updateStatus(.failed, detail: "Error iniciando AVAudioEngine")
            journal.log(
                component: "AUDIO",
                severity: .error,
                code: "AUDIO_ENGINE_ERROR",
                message: error.localizedDescription,
                fields: ["cause": (error as NSError).domain + "(\((error as NSError).code))"]
            )
        }
    }

    private func armSampleWatchdogOnControlQueue(generation: Int64, sampleRate: Int) {
        sampleWatchdogTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: audioControlQueue)
        timer.schedule(deadline: .now() + .milliseconds(2_500))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.lifecycle.state == .running else { return }
            self.poolLock.lock()
            let sameGen = (self.activeGeneration == generation)
            let delivered = self.samplesDeliveredForGeneration
            self.poolLock.unlock()
            if sameGen && delivered == 0 {
                self.updateStatus(.noSamples, detail: "Sin muestras DSP tras 2.5 s (\(sampleRate) Hz)")
                self.journal.log(
                    component: "AUDIO",
                    severity: .warn,
                    code: "MIC_NO_SAMPLES_WARNING",
                    message: "No llegaron muestras al DSP tras 2.5 s de iniciar captura",
                    fields: ["inputPort": self.activeInputDescription, "sampleRate": "\(sampleRate)"]
                )
            }
        }
        sampleWatchdogTimer = timer
        timer.resume()
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer, generation: Int64) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let totalIncoming = Int(buffer.frameLength)
        guard totalIncoming > 0 else { return }
        let nowMs = Self.nowMs()

        var slotsQueued = 0
        poolLock.lock()
        guard generation == activeGeneration else {
            poolLock.unlock()
            return
        }

        var offset = 0
        while offset < totalIncoming {
            let space = fftSize - stagingFillCount
            let toCopy = min(space, totalIncoming - offset)
            stagingSamples.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: stagingFillCount).assign(from: channelData.advanced(by: offset), count: toCopy)
            }
            stagingFillCount += toCopy
            offset += toCopy

            if stagingFillCount == fftSize {
                stagingFillCount = 0
                guard let slotIdx = freeSlots.popLast() else {
                    droppedFramesCount += 1
                    poolLock.unlock()
                    onDroppedFrame?()
                    return
                }
                let copyCount = fftSize
                stagingSamples.withUnsafeBufferPointer { src in
                    slotBuffers[slotIdx].withUnsafeMutableBufferPointer { dst in
                        dst.baseAddress!.assign(from: src.baseAddress!, count: copyCount)
                    }
                }
                pendingSlots.append((slotIdx, copyCount, nowMs, generation))
                slotsQueued += 1
            }
        }
        poolLock.unlock()

        for _ in 0..<slotsQueued {
            dspQueue.async { [weak self] in
                self?.drainNextPendingSlot()
            }
        }
    }

    private func drainNextPendingSlot() {
        poolLock.lock()
        guard let item = pendingSlots.first else {
            poolLock.unlock()
            return
        }
        pendingSlots.removeFirst()
        guard item.generation == activeGeneration else {
            freeSlots.append(item.index)
            poolLock.unlock()
            return
        }
        let samples = slotBuffers[item.index]
        poolLock.unlock()

        let features = dsp.process(samples: samples, count: item.count, timestampMs: item.timestampMs, captureGeneration: item.generation)

        poolLock.lock()
        freeSlots.append(item.index)
        let stillValid = (item.generation == activeGeneration)
        var isFirstSample = false
        if stillValid {
            samplesDeliveredForGeneration += 1
            isFirstSample = (samplesDeliveredForGeneration == 1)
        }
        poolLock.unlock()

        guard stillValid else { return }
        latencyLock.lock()
        latencySamples.append(features.processingLatencyMs)
        if latencySamples.count > 200 { latencySamples.removeFirst() }
        latencyLock.unlock()

        if isFirstSample {
            journal.log(
                component: "AUDIO",
                severity: .info,
                code: "MIC_FIRST_SAMPLE",
                message: "Primera muestra procesada por DSP",
                fields: ["inputPort": activeInputDescription, "latencyMs": String(format: "%.2f", features.processingLatencyMs)]
            )
            updateStatus(.running, detail: "Analizando en \(activeInputDescription) (\(fftSize) pts, sin grabación)")
        }

        onFeatures?(features)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        audioControlQueue.async { [weak self] in
            guard let self = self else { return }
            switch type {
            case .began:
                self.wasRunningBeforeInterruption = (self.lifecycle.state == .running || self.lifecycle.state == .starting)
                self.stopOnControlQueue(reason: "interrupcion_audio")
                self.updateStatus(.interrupted, detail: "Sesión de audio interrumpida")
                self.journal.log(component: "AUDIO", severity: .warn, code: "AUDIO_INTERRUPTED", message: "Interrupción iniciada")
            case .ended:
                let optsRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
                if self.wasRunningBeforeInterruption && opts.contains(.shouldResume) {
                    self.wasRunningBeforeInterruption = false
                    self.journal.log(component: "AUDIO", severity: .info, code: "AUDIO_RESUMED", message: "Reanudando captura tras interrupción")
                    self.start()
                }
            @unknown default:
                break
            }
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        let info = notification.userInfo
        let reason: AVAudioSession.RouteChangeReason?
        if let reasonRaw = info?[AVAudioSession.routeChangeReasonKey] as? UInt {
            reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
        } else {
            reason = nil
        }
        let kind = Self.mapRouteChangeReason(reason)

        audioControlQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.lifecycle.state == .running else { return }

            let session = AVAudioSession.sharedInstance()
            let sampleRate = Int(session.sampleRate > 0 ? session.sampleRate : self.engine.inputNode.outputFormat(forBus: 0).sampleRate)
            let newSig = sampleRate > 0 ? self.currentRouteSignature(session: session, sampleRate: sampleRate) : nil
            let prevUID = self.lifecycle.currentSignature?.inputPortUID ?? "none"
            let nowMs = Self.nowMs()
            let decision = self.lifecycle.evaluateRouteChange(kind: kind, newSignature: newSig, nowMs: nowMs)

            self.journal.log(
                component: "AUDIO",
                severity: .info,
                code: decision.shouldRestart ? "AUDIO_ROUTE_CHANGE_RESTART" : "AUDIO_ROUTE_CHANGE_IGNORED",
                message: decision.shouldRestart ? "Programando reinicio con debounce por cambio físico de ruta" : "Cambio de ruta ignorado",
                fields: [
                    "reason": kind.rawValue,
                    "decision": decision.reason,
                    "prevUID": prevUID,
                    "newUID": newSig?.inputPortUID ?? "none",
                    "newPort": newSig?.inputPortType ?? "none",
                    "newRate": "\(newSig?.sampleRate ?? 0)",
                    "generation": "\(self.lifecycle.captureGeneration)"
                ]
            )

            guard decision.shouldRestart else { return }
            guard let expectedGen = self.lifecycle.scheduleRouteRestart(nowMs: nowMs) else { return }

            self.pendingRouteRestartWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard let newGen = self.lifecycle.beginDeferredRouteRestart(expectedGeneration: expectedGen, nowMs: Self.nowMs()) else {
                    self.journal.log(
                        component: "AUDIO",
                        severity: .info,
                        code: "AUDIO_ROUTE_RESTART_STALE_IGNORED",
                        message: "Reinicio de ruta descartado por generación obsoleta o estado detenido",
                        fields: ["expectedGeneration": "\(expectedGen)", "currentGeneration": "\(self.lifecycle.captureGeneration)"]
                    )
                    return
                }

                self.sampleWatchdogTimer?.cancel()
                self.sampleWatchdogTimer = nil
                self.poolLock.lock()
                self.activeGeneration = newGen
                self.samplesDeliveredForGeneration = 0
                self.stagingFillCount = 0
                for item in self.pendingSlots { self.freeSlots.append(item.index) }
                self.pendingSlots.removeAll()
                self.poolLock.unlock()

                self.engine.inputNode.removeTap(onBus: 0)
                self.engine.stop()
                self.engine.reset()
                self.beginEngineCaptureOnControlQueue(configureSession: false)
            }
            self.pendingRouteRestartWorkItem = workItem
            self.audioControlQueue.asyncAfter(deadline: .now() + .milliseconds(1_500), execute: workItem)
        }
    }

    private func currentRouteSignature(session: AVAudioSession, sampleRate: Int) -> AudioRouteSignature {
        if let input = session.currentRoute.inputs.first {
            return AudioRouteSignature(
                inputPortType: input.portType.rawValue,
                inputPortUID: input.uid,
                sampleRate: sampleRate
            )
        }
        return AudioRouteSignature(inputPortType: "none", inputPortUID: "none", sampleRate: sampleRate)
    }

    private static func mapRouteChangeReason(_ reason: AVAudioSession.RouteChangeReason?) -> AudioRouteChangeKind {
        guard let reason = reason else { return .unknown }
        switch reason {
        case .newDeviceAvailable: return .newDeviceAvailable
        case .oldDeviceUnavailable: return .oldDeviceUnavailable
        case .categoryChange: return .categoryChange
        case .override: return .override
        case .wakeFromSleep: return .wakeFromSleep
        case .noSuitableRouteForCategory: return .noSuitableRouteForCategory
        case .routeConfigurationChange: return .routeConfigurationChange
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    private func updateStatus(_ status: MicrophoneStatus, detail: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChange?(status, detail)
        }
    }

    private static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
    }
}
#endif
