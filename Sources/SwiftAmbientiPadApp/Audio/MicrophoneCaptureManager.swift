#if canImport(AVFoundation)
import Foundation
import AVFoundation
import SwiftAmbientCore

public enum MicrophoneStatus: String {
    case stopped = "Detenido"
    case requestingPermission = "Solicitando permiso"
    case denied = "Permiso denegado"
    case running = "Activo (micrófono)"
    case interrupted = "Interrumpido"
    case failed = "Error de captura"
}

/// Exclusive microphone-only AVAudioEngine capture manager (v1.0.1).
/// - Pre-allocated reusable slot pool (zero per-callback array allocations).
/// - Bounded processing queue; drops stale frames when saturated.
/// - Generation-safe cancellation on stop, interruption, or route change.
public final class MicrophoneCaptureManager {
    public var onFeatures: ((AudioFrameFeatures) -> Void)?
    public var onDroppedFrame: (() -> Void)?
    public var onStatusChange: ((MicrophoneStatus, String) -> Void)?

    private let engine = AVAudioEngine()
    private let dspQueue = DispatchQueue(label: "com.swiftambientpro.ipad.dsp", qos: .userInteractive)
    private let journal: EventJournal
    private let dsp: DspPipeline
    private let fftSize: Int
    private let maxSlots: Int

    // Pre-allocated reusable frame pool
    private let poolLock = NSLock()
    private var slotBuffers: [[Float]]
    private var freeSlots: [Int]
    private var pendingSlots: [(index: Int, count: Int, timestampMs: Int64, generation: Int64)] = []
    private var activeGeneration: Int64 = 0
    private var isRunning = false
    private var wasRunningBeforeInterruption = false
    public private(set) var droppedFramesCount: Int64 = 0

    private var latencySamples: [Double] = []
    private let latencyLock = NSLock()

    public init(journal: EventJournal, fftSize: Int = 1024, maxPendingSlots: Int = 2) {
        self.journal = journal
        self.fftSize = (fftSize == 2048) ? 2048 : 1024
        self.maxSlots = max(2, min(4, maxPendingSlots))
        self.dsp = DspPipeline(sampleRate: 44_100, fftSize: self.fftSize, highPassForCarMic: true)
        self.slotBuffers = (0..<self.maxSlots).map { _ in [Float](repeating: 0, count: (fftSize == 2048) ? 2048 : 1024) }
        self.freeSlots = Array(0..<self.maxSlots)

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
        stop()
        NotificationCenter.default.removeObserver(self)
    }

    public func configure(inputGain: Double, noiseGateMultiplier: Double) {
        dspQueue.async {
            self.dsp.configure(inputGain: inputGain, noiseGateMultiplier: noiseGateMultiplier)
        }
    }

    public func start() {
        let session = AVAudioSession.sharedInstance()
        updateStatus(.requestingPermission, detail: "Verificando permiso de micrófono")
        session.requestRecordPermission { [weak self] granted in
            guard let self = self else { return }
            if !granted {
                self.updateStatus(.denied, detail: "Activa el permiso de micrófono en Ajustes de iPadOS")
                self.journal.log(component: "AUDIO", severity: .warn, code: "MIC_PERMISSION_DENIED", message: "Permiso de micrófono denegado")
                return
            }
            self.beginEngineCapture()
        }
    }

    public func stop() {
        poolLock.lock()
        activeGeneration += 1
        // Return all pending slots to free pool immediately (cancels pending work)
        for item in pendingSlots { freeSlots.append(item.index) }
        pendingSlots.removeAll()
        let runningNow = isRunning
        isRunning = false
        poolLock.unlock()

        if runningNow {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            journal.log(component: "AUDIO", severity: .info, code: "MIC_STOP", message: "Captura detenida y cola cancelada")
        }
        updateStatus(.stopped, detail: "Micrófono inactivo")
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

    private func beginEngineCapture() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetooth, .mixWithOthers])
            try session.setActive(true)
        } catch {
            updateStatus(.failed, detail: "No se pudo configurar AVAudioSession")
            journal.log(component: "AUDIO", severity: .error, code: "AUDIO_SESSION_ERROR", message: error.localizedDescription)
            return
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            updateStatus(.failed, detail: "Frecuencia de muestreo inválida")
            return
        }

        poolLock.lock()
        activeGeneration += 1
        let gen = activeGeneration
        for item in pendingSlots { freeSlots.append(item.index) }
        pendingSlots.removeAll()
        poolLock.unlock()

        dspQueue.async {
            self.dsp.configure(sampleRate: format.sampleRate, highPassForCarMic: true)
            self.dsp.resetAnalysis()
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize), format: format) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer, generation: gen)
        }

        do {
            try engine.start()
            poolLock.lock()
            isRunning = true
            poolLock.unlock()
            updateStatus(.running, detail: "Analizando a \(Int(format.sampleRate)) Hz (\(fftSize) pts, sin grabación)")
            journal.log(component: "AUDIO", severity: .info, code: "MIC_START", message: "AVAudioEngine iniciado", fields: ["sampleRate": "\(Int(format.sampleRate))", "fftSize": "\(fftSize)"])
        } catch {
            updateStatus(.failed, detail: "Error iniciando AVAudioEngine")
            journal.log(component: "AUDIO", severity: .error, code: "AUDIO_ENGINE_ERROR", message: error.localizedDescription)
        }
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer, generation: Int64) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let count = min(Int(buffer.frameLength), fftSize)
        guard count > 0 else { return }
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000.0)

        poolLock.lock()
        guard generation == activeGeneration else {
            poolLock.unlock()
            return
        }
        guard let slotIdx = freeSlots.popLast() else {
            // Bounded queue saturated: drop incoming stale frame cleanly
            droppedFramesCount += 1
            poolLock.unlock()
            onDroppedFrame?()
            return
        }
        slotBuffers[slotIdx].withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.assign(from: channelData, count: count)
        }
        pendingSlots.append((slotIdx, count, nowMs, generation))
        poolLock.unlock()

        dspQueue.async { [weak self] in
            self?.drainNextPendingSlot()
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
        poolLock.unlock()

        guard stillValid else { return }
        latencyLock.lock()
        latencySamples.append(features.processingLatencyMs)
        if latencySamples.count > 200 { latencySamples.removeFirst() }
        latencyLock.unlock()
        onFeatures?(features)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            wasRunningBeforeInterruption = isRunning
            stop()
            updateStatus(.interrupted, detail: "Sesión de audio interrumpida")
            journal.log(component: "AUDIO", severity: .warn, code: "AUDIO_INTERRUPTED", message: "Interrupción iniciada")
        case .ended:
            let optsRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
            if wasRunningBeforeInterruption && opts.contains(.shouldResume) {
                wasRunningBeforeInterruption = false
                beginEngineCapture()
                journal.log(component: "AUDIO", severity: .info, code: "AUDIO_RESUMED", message: "Reanudando captura tras interrupción")
            }
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        journal.log(component: "AUDIO", severity: .info, code: "AUDIO_ROUTE_CHANGE", message: "Cambio de ruta detectado; reevaluando captura")
        if isRunning {
            stop()
            beginEngineCapture()
        }
    }

    private func updateStatus(_ status: MicrophoneStatus, detail: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChange?(status, detail)
        }
    }
}
#endif
