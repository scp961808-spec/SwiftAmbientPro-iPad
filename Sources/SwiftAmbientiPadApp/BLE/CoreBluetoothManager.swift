#if canImport(CoreBluetooth)
import Foundation
import CoreBluetooth
import SwiftAmbientCore

public protocol CoreBluetoothManagerDelegate: AnyObject {
    func bleManager(_ manager: CoreBluetoothManager, didChangeState state: BleConnectionState, detail: String)
    func bleManager(_ manager: CoreBluetoothManager, didUpdateDiscoveredDevices devices: [DiscoveredBleDevice])
    func bleManager(_ manager: CoreBluetoothManager, didSelectProfile result: ProfileSelectionResult)
    func bleManager(_ manager: CoreBluetoothManager, didChangeInitPhase phase: BleInitPhase, detail: String)
    func bleManager(_ manager: CoreBluetoothManager, didFinishInitialization profile: ProtocolEncoder)
    func bleManager(_ manager: CoreBluetoothManager, didConfirmWrite commandId: UInt64, latencyMs: Int64)
    func bleManager(_ manager: CoreBluetoothManager, didReceiveControllerResponse hex: String)
}

/// Native CoreBluetooth transport (v1.0.2) with:
/// - Explicit device selection (never silently connects to the first unknown peripheral).
/// - Respects `preferredProfileId` when compatible with real discovered GATT services/characteristics.
/// - Distinct lifecycle states: scanning -> connecting -> discovering -> initializing -> ready.
/// - Handles `didUpdateNotificationStateFor` and `didUpdateValueFor` callbacks.
/// - Never counts write-without-response as GATT confirmation or GATT ACK as physical output.
/// - No automatic protocol sweeping or random commands.
public final class CoreBluetoothManager: NSObject {
    public weak var delegate: CoreBluetoothManagerDelegate?

    private let bleQueue = DispatchQueue(label: "com.swiftambientpro.ipad.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var discoveredPeripherals: [UUID: (peripheral: CBPeripheral, info: DiscoveredBleDevice)] = [:]
    private var discoveredServiceModels: [DiscoveredGattService] = []
    private var pendingCharacteristicServiceIds: Set<String> = []

    private let commandQueue = BleCommandQueue()
    private let scheduler = PredictiveBleScheduler(minWriteGapMs: 50, defaultCadenceMs: 100, maxCadenceMs: 350)
    private let reconnectPolicy = ReconnectPolicy()
    private let journal: EventJournal

    private var preferredProfileId: String? = "ledble_ffe0_v1"
    private var targetPeripheralId: UUID?
    private var activeProfile: ProtocolEncoder = ProtocolRegistry.defaultProfile()
    private var lastSelectionResult: ProfileSelectionResult?

    private var state: BleConnectionState = .disconnected
    private var initPhase: BleInitPhase = .idle
    private var operationState: BleOperationState = .idle
    private var generation: Int64 = 1
    private var nextCommandId: UInt64 = 1
    private var pendingHandshakeCommandIds: Set<UInt64> = []
    private var expectedNotifyEnableCharUUID: String?
    private var pendingTimedOutWithResponseCallbacks: Int = 0
    private var lastRgbQueuedLogMs: Int64 = 0

    private var dispatchTimer: DispatchSourceTimer?
    private var scanTimer: DispatchSourceTimer?
    private var scanFallbackTimer: DispatchSourceTimer?
    private var connectTimeoutTimer: DispatchSourceTimer?
    private var discoveryTimeoutTimer: DispatchSourceTimer?
    private var handshakeDelayTimer: DispatchSourceTimer?
    private var reconnectTimer: DispatchSourceTimer?
    private var writeTimeoutTimer: DispatchSourceTimer?
    private var initTimeoutTimer: DispatchSourceTimer?
    private var handshakeSettleTimer: DispatchSourceTimer?
    private var isBroadScanActive = false
    private var usedBroadServiceDiscovery = false
    private var autoReconnect = true
    private var desiredPowerOn = true
    private var userExplicitScan = false
    public private(set) var lastPeripheralMaskedId: String = "—"

    public init(journal: EventJournal) {
        self.journal = journal
        super.init()
        self.central = CBCentralManager(delegate: self, queue: bleQueue)
    }

    public var currentState: BleConnectionState { state }
    public var currentProfile: ProtocolEncoder { activeProfile }
    public var currentInitPhase: BleInitPhase { initPhase }

    public func setAutoReconnect(_ enabled: Bool) {
        bleQueue.async { self.autoReconnect = enabled }
    }

    public func setDesiredPowerOn(_ on: Bool) {
        bleQueue.async {
            self.desiredPowerOn = on
            if !on {
                self.reconnectTimer?.cancel(); self.reconnectTimer = nil
                self.reconnectPolicy.pause()
            }
        }
    }

    public func advanceModeGeneration() {
        bleQueue.async {
            self.commandQueue.dropPendingRgbFrames()
        }
    }

    public func setPreferredProfileId(_ id: String?) {
        bleQueue.async {
            let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.preferredProfileId = (trimmed?.isEmpty == false) ? trimmed : nil
            self.commandQueue.updateSessionMetadata(requestedProfileId: self.preferredProfileId ?? "auto")
        }
    }

    public func setSelectedPeripheralId(_ uuidString: String?) {
        bleQueue.async {
            if let s = uuidString?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = UUID(uuidString: s) {
                self.targetPeripheralId = parsed
                self.commandQueue.updateSessionMetadata(selectedPeripheralMaskedId: FrameUtils.maskIdentifier(s))
            } else {
                self.targetPeripheralId = nil
                self.commandQueue.updateSessionMetadata(selectedPeripheralMaskedId: "—")
            }
        }
    }

    public func clearSelectedPeripheral() {
        bleQueue.async {
            self.targetPeripheralId = nil
            self.commandQueue.updateSessionMetadata(selectedPeripheralMaskedId: "—")
            self.journal.log(component: "BLE", severity: .info, code: "SELECTED_PERIPHERAL_CLEARED", message: "Selección guardada de controlador eliminada")
        }
    }

    public func startScanAndConnect() {
        bleQueue.async {
            guard self.central.state == .poweredOn else {
                self.updateState(.disconnected, detail: "Bluetooth apagado o no autorizado")
                return
            }
            self.userExplicitScan = true
            self.reconnectPolicy.begin(nowMs: Self.nowMs())
            self.beginScanLocked(reason: self.targetPeripheralId == nil ? "escaneo_manual_sin_objetivo" : "buscando_objetivo_guardado")
        }
    }

    public func connect(toDeviceId uuidString: String) {
        bleQueue.async {
            guard let uuid = UUID(uuidString: uuidString),
                  let entry = self.discoveredPeripherals[uuid] else {
                self.journal.log(component: "BLE", severity: .warn, code: "DEVICE_NOT_FOUND", message: "El dispositivo seleccionado ya no está en la lista de escaneo")
                return
            }
            self.targetPeripheralId = uuid
            self.userExplicitScan = false
            self.connectToPeripheralLocked(entry.peripheral, name: entry.info.name, reason: "seleccion_manual_usuario")
        }
    }

    /// Switches manually between compatible profiles for the currently connected peripheral
    /// and re-runs initialization cleanly without sweeping protocols or sending random commands.
    public func selectProfileManually(_ profileId: String) {
        bleQueue.async {
            self.preferredProfileId = profileId
            self.commandQueue.updateSessionMetadata(requestedProfileId: profileId)

            guard let p = self.peripheral, p.state == .connected, !self.discoveredServiceModels.isEmpty else {
                self.journal.log(
                    component: "BLE",
                    severity: .info,
                    code: "PROFILE_PREFERENCE_SAVED",
                    message: "Perfil preferido actualizado a \(profileId); se aplicará al conectar",
                    fields: ["requestedProfileId": profileId]
                )
                return
            }

            self.generation += 1
            self.operationState = .idle
            self.pendingTimedOutWithResponseCallbacks = 0
            self.cancelInitTimersLocked()
            self.writeTimeoutTimer?.cancel(); self.writeTimeoutTimer = nil
            self.pendingHandshakeCommandIds.removeAll()
            self.commandQueue.clearAll()
            self.scheduler.reset()

            self.applyProfileAndBeginInitializationLocked(peripheral: p, services: self.discoveredServiceModels)
        }
    }

    public func disconnectManually() {
        bleQueue.async {
            self.reconnectPolicy.pauseByUser()
            self.userExplicitScan = false
            self.generation += 1
            self.operationState = .idle
            self.pendingTimedOutWithResponseCallbacks = 0
            self.setInitPhase(.idle, detail: "Desconectado")
            self.cancelTimersLocked()
            self.central.stopScan()
            self.commandQueue.clearAll()
            self.pendingHandshakeCommandIds.removeAll()
            if let p = self.peripheral {
                self.central.cancelPeripheralConnection(p)
            }
            self.peripheral = nil
            self.writeCharacteristic = nil
            self.notifyCharacteristic = nil
            self.discoveredServiceModels.removeAll()
            self.pendingCharacteristicServiceIds.removeAll()
            self.updateState(.disconnected, detail: "Desconectado por el usuario")
            self.journal.log(component: "BLE", severity: .info, code: "USER_DISCONNECT", message: "Desconexión manual solicitada")
        }
    }

    public func enqueuePower(on: Bool) {
        bleQueue.async {
            self.enqueueLocked(kind: .power, bytes: self.activeProfile.encodePower(on: on), maxAgeMs: 5_000, label: on ? "power_on" : "power_off")
        }
    }

    public func enqueueRgb(_ rgb: Rgb, isBeat: Bool = false) {
        bleQueue.async {
            self.enqueueLocked(kind: isBeat ? .beatRgb : .rgb, bytes: self.activeProfile.encodeRgb(rgb), maxAgeMs: 600, label: rgb.hexString)
        }
    }

    public func enqueueBrightness(percent: Int) {
        bleQueue.async {
            self.enqueueLocked(kind: .brightness, bytes: self.activeProfile.encodeBrightness(percent: percent), maxAgeMs: 3_000, label: "brightness_\(percent)")
        }
    }

    public func recordManualPhysicalConfirmation(note: String) {
        bleQueue.async {
            self.commandQueue.recordManualPhysicalConfirmation(note: note)
            self.journal.log(component: "BLE", severity: .info, code: "PHYSICAL_CONFIRM_MANUAL", message: note)
        }
    }

    public func recordManualNoChangeReport(note: String) {
        bleQueue.async {
            self.commandQueue.recordManualNoChangeReport(note: note)
            self.journal.log(component: "BLE", severity: .warn, code: "PHYSICAL_NO_CHANGE_MANUAL", message: note)
        }
    }

    public func telemetrySnapshot() -> BleTelemetryCounters {
        commandQueue.snapshotTelemetry()
    }

    public func latencySnapshot() -> LatencyStats {
        let p = scheduler.latencyPercentilesMs()
        return LatencyStats(
            sampleCount: p.count,
            p50Ms: p.p50,
            p95Ms: p.p95,
            p99Ms: p.p99,
            unit: "ms",
            note: "Latencia entre escritura con respuesta y callback GATT confirmado (no incluye sin-respuesta ni tiempo físico LED)."
        )
    }

    private func enqueueLocked(kind: BleCommandKind, bytes: [UInt8], maxAgeMs: Int64, label: String, forceWithResponse: Bool? = nil) {
        let cmd = BleCommand(
            id: nextCommandId,
            kind: kind,
            bytes: bytes,
            generation: generation,
            createdAtMs: Self.nowMs(),
            maxAgeMs: maxAgeMs,
            requiresResponse: forceWithResponse,
            label: label
        )
        nextCommandId += 1
        commandQueue.enqueue(cmd, currentGeneration: generation)
        if kind == .handshake {
            pendingHandshakeCommandIds.insert(cmd.id)
        }
        let isRgb = (kind == .rgb || kind == .beatRgb)
        let nowMs = Self.nowMs()
        let shouldLogQueued = !isRgb || (nowMs - lastRgbQueuedLogMs >= 2_000)
        if shouldLogQueued {
            if isRgb { lastRgbQueuedLogMs = nowMs }
            journal.log(
                component: "BLE",
                severity: .info,
                code: "RGB_QUEUED",
                message: label,
                fields: [
                    "kind": kind.rawValue,
                    "commandId": "\(cmd.id)",
                    "profile": activeProfile.id,
                    "hex": FrameUtils.toHexString(bytes)
                ]
            )
        }
        ensureDispatchLoopLocked()
    }

    private func beginScanLocked(reason: String) {
        central.stopScan()
        scanTimer?.cancel(); scanTimer = nil
        scanFallbackTimer?.cancel(); scanFallbackTimer = nil
        reconnectTimer?.cancel(); reconnectTimer = nil
        isBroadScanActive = false
        discoveredPeripherals.removeAll()
        publishDiscoveredDevicesLocked()
        updateState(.scanning, detail: targetPeripheralId == nil ? "Elige un controlador en Ajustes o lista..." : "Buscando controlador guardado...")

        let ffe0 = CBUUID(string: "FFE0")
        let fff0 = CBUUID(string: "FFF0")
        central.scanForPeripherals(withServices: [ffe0, fff0], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        journal.log(
            component: "BLE",
            severity: .info,
            code: "SCAN_START",
            message: "Escaneo BLE acotado iniciado (FFE0/FFF0) con fallback amplio a los 5 s",
            fields: [
                "reason": reason,
                "targetMaskedId": targetPeripheralId.map { FrameUtils.maskIdentifier($0.uuidString) } ?? "ninguno"
            ]
        )

        // Fallback to broad scan after 5 s for LEDBLE / ELK-BLEDOM / Triones clones that omit FFE0 from primary ADV.
        let fallbackTimer = DispatchSource.makeTimerSource(queue: bleQueue)
        fallbackTimer.schedule(deadline: .now() + .seconds(5))
        fallbackTimer.setEventHandler { [weak self] in
            guard let self = self, self.state == .scanning else { return }
            let hasLedCandidate = self.discoveredPeripherals.values.contains { $0.info.isLikelyLed }
            let shouldExpand = !hasLedCandidate || self.targetPeripheralId != nil
            guard shouldExpand else { return }
            self.isBroadScanActive = true
            self.central.stopScan()
            self.central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            self.updateState(.scanning, detail: "Ampliando búsqueda BLE (LEDBLE / ELK-BLEDOM / Triones)...")
            self.journal.log(
                component: "BLE",
                severity: .info,
                code: "SCAN_FALLBACK_BROAD",
                message: "Activando escaneo amplio para periféricos sin UUID FFE0 en advertising primario",
                fields: ["reason": reason, "candidatesBefore": "\(self.discoveredPeripherals.count)"]
            )
        }
        scanFallbackTimer = fallbackTimer
        fallbackTimer.resume()

        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + .seconds(15))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.state == .scanning else { return }
            self.scanFallbackTimer?.cancel(); self.scanFallbackTimer = nil
            self.central.stopScan()
            let count = self.discoveredPeripherals.count
            let cause = count > 0 ? "candidatos_sin_seleccion_manual" : "sin_controlador_ledble_tras_15s_con_fallback_amplio"
            if count > 0 && self.targetPeripheralId == nil {
                self.updateState(.disconnected, detail: "Se encontraron \(count) dispositivos; elige uno manualmente")
            } else {
                self.updateState(.disconnected, detail: "Tiempo de búsqueda agotado")
            }
            self.journal.log(
                component: "BLE",
                severity: .warn,
                code: "SCAN_TIMEOUT",
                message: count > 0 ? "Escaneo finalizado con \(count) candidatos sin selección automática" : "Sin controlador LED compatible tras 15 s",
                fields: [
                    "candidates": "\(count)",
                    "cause": cause,
                    "broadFallbackUsed": "\(self.isBroadScanActive)"
                ]
            )
            self.isBroadScanActive = false
        }
        scanTimer = timer
        timer.resume()
    }

    private func connectToPeripheralLocked(_ peripheral: CBPeripheral, name: String, reason: String) {
        scanTimer?.cancel(); scanTimer = nil
        scanFallbackTimer?.cancel(); scanFallbackTimer = nil
        connectTimeoutTimer?.cancel(); connectTimeoutTimer = nil
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
        reconnectTimer?.cancel(); reconnectTimer = nil
        isBroadScanActive = false
        usedBroadServiceDiscovery = false
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        generation += 1
        let connGen = generation
        operationState = .idle
        pendingTimedOutWithResponseCallbacks = 0
        setInitPhase(.idle, detail: "Conectando")
        discoveredServiceModels.removeAll()
        pendingCharacteristicServiceIds.removeAll()
        writeCharacteristic = nil
        notifyCharacteristic = nil

        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        lastPeripheralMaskedId = masked
        commandQueue.updateSessionMetadata(selectedPeripheralMaskedId: masked, lastPeripheralMaskedId: masked)
        updateState(.connecting, detail: "Conectando a \(name) (\(masked))")
        journal.log(
            component: "BLE",
            severity: .info,
            code: "CONNECT_START",
            message: "Conectando a \(name)",
            fields: ["maskedId": masked, "reason": reason, "generation": "\(connGen)"]
        )

        let connTimer = DispatchSource.makeTimerSource(queue: bleQueue)
        connTimer.schedule(deadline: .now() + .seconds(15))
        connTimer.setEventHandler { [weak self] in
            guard let self = self, self.generation == connGen, self.state == .connecting else { return }
            self.connectTimeoutTimer?.cancel(); self.connectTimeoutTimer = nil
            self.journal.log(
                component: "BLE",
                severity: .warn,
                code: "CONNECT_TIMEOUT",
                message: "Timeout de conexión BLE tras 15 s",
                fields: ["maskedId": masked, "cause": "connect_timeout_15s"]
            )
            if let p = self.peripheral, p.state != .disconnected {
                self.central.cancelPeripheralConnection(p)
            } else {
                self.updateState(.disconnected, detail: "Timeout de conexión (\(masked))")
            }
        }
        connectTimeoutTimer = connTimer
        connTimer.resume()

        central.connect(peripheral, options: nil)
    }

    private func applyProfileAndBeginInitializationLocked(peripheral: CBPeripheral, services: [DiscoveredGattService]) {
        let selection = ProtocolRegistry.selectProfile(
            preferredProfileId: preferredProfileId,
            deviceName: peripheral.name,
            services: services
        )
        lastSelectionResult = selection
        activeProfile = ProtocolRegistry.byId(selection.profileId) ?? ProtocolRegistry.defaultProfile()

        commandQueue.updateSessionMetadata(
            requestedProfileId: selection.requestedProfileId ?? "auto",
            appliedProfileId: activeProfile.id,
            selectionReason: selection.appliedReason,
            mismatchReason: selection.mismatchReason ?? ""
        )

        if let mismatch = selection.mismatchReason {
            journal.log(
                component: "BLE",
                severity: .warn,
                code: "PROFILE_MISMATCH",
                message: mismatch,
                fields: [
                    "requestedProfileId": selection.requestedProfileId ?? "auto",
                    "appliedProfileId": activeProfile.id,
                    "compatible": selection.compatibleProfileIds.joined(separator: ",")
                ]
            )
        }

        journal.log(
            component: "BLE",
            severity: .info,
            code: "PROFILE_SELECTED",
            message: "Perfil aplicado: \(activeProfile.id) (\(selection.appliedReason))",
            fields: [
                "requestedProfileId": selection.requestedProfileId ?? "auto",
                "appliedProfileId": activeProfile.id,
                "reason": selection.appliedReason,
                "usedFallback": "\(selection.usedFallback)",
                "compatible": selection.compatibleProfileIds.joined(separator: ",")
            ]
        )

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didSelectProfile: selection)
        }

        // Bind characteristics strictly to the active profile and actually discovered properties.
        guard let matchedService = peripheral.services?.first(where: {
            ProtocolRegistry.uuidMatches($0.uuid.uuidString, activeProfile.serviceUUID)
        }),
        let chars = matchedService.characteristics else {
            setInitPhase(.failed, detail: "Servicio no disponible para \(activeProfile.id)")
            updateState(.degraded, detail: "Servicio \(ProtocolRegistry.shortUUID(activeProfile.serviceUUID)) no encontrado")
            journal.log(component: "BLE", severity: .error, code: "INIT_FAILED_NO_SERVICE", message: "No se encontró servicio requerido por \(activeProfile.id)")
            return
        }

        let foundWrite = chars.first { ch in
            ProtocolRegistry.uuidMatches(ch.uuid.uuidString, activeProfile.writeCharUUID) &&
            (ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse))
        }
        let foundNotify = activeProfile.notifyCharUUID.flatMap { notifyUUID in
            chars.first { ch in
                ProtocolRegistry.uuidMatches(ch.uuid.uuidString, notifyUUID) &&
                (ch.properties.contains(.notify) || ch.properties.contains(.indicate))
            }
        }

        writeCharacteristic = foundWrite
        notifyCharacteristic = foundNotify

        let writeShort = foundWrite.map { ProtocolRegistry.shortUUID($0.uuid.uuidString) } ?? "ninguna"
        let notifyShort = foundNotify.map { ProtocolRegistry.shortUUID($0.uuid.uuidString) } ?? "ninguna"
        let writeProps = foundWrite.map { Self.describeProperties($0.properties).joined(separator: "|") } ?? "none"

        commandQueue.updateSessionMetadata(writeCharUUID: writeShort, notifyCharUUID: notifyShort)

        guard foundWrite != nil else {
            setInitPhase(.failed, detail: "Sin característica de escritura compatible")
            updateState(.degraded, detail: "No se encontró \(ProtocolRegistry.shortUUID(activeProfile.writeCharUUID)) con escritura")
            journal.log(
                component: "BLE",
                severity: .error,
                code: "INIT_FAILED_NO_WRITE_CHAR",
                message: "Falta característica de escritura compatible para \(activeProfile.id)",
                fields: ["expectedChar": ProtocolRegistry.shortUUID(activeProfile.writeCharUUID)]
            )
            return
        }

        // Transition to INITIALIZING (never mark READY before notifications & handshake finish!)
        updateState(.initializing, detail: "Inicializando \(activeProfile.displayName)...")
        journal.log(
            component: "BLE",
            severity: .info,
            code: "INIT_START",
            message: "Iniciando secuencia de inicialización para \(activeProfile.id)",
            fields: [
                "writeChar": writeShort,
                "writeProps": writeProps,
                "notifyChar": notifyShort
            ]
        )

        if let nch = foundNotify {
            setInitPhase(.enablingNotifications, detail: "Habilitando notificaciones en \(notifyShort)")
            expectedNotifyEnableCharUUID = nch.uuid.uuidString
            peripheral.setNotifyValue(true, for: nch)
            armInitTimeoutLocked(expectedPhase: .enablingNotifications, generation: generation) { [weak self] in
                guard let self = self else { return }
                self.journal.log(
                    component: "BLE",
                    severity: .warn,
                    code: "NOTIFY_ENABLE_TIMEOUT",
                    message: "Timeout habilitando notificaciones en \(notifyShort); continuando con handshake"
                )
                self.expectedNotifyEnableCharUUID = nil
                self.beginHandshakeLocked()
            }
        } else {
            beginHandshakeLocked()
        }
    }

    private func beginHandshakeLocked() {
        let frames = activeProfile.handshakeFrames()
        guard !frames.isEmpty else {
            completeInitializationLocked(reason: "perfil_sin_handshake")
            return
        }

        let gen = generation
        let requiresSettle = activeProfile.capabilities.requiresHandshake2A
        setInitPhase(
            .sendingHandshake,
            detail: requiresSettle
                ? "Estabilizando controlador FFE0 (300 ms) antes del handshake"
                : "Enviando \(frames.count) tramas de inicialización"
        )
        pendingHandshakeCommandIds.removeAll()

        let dispatchFrames: () -> Void = { [weak self] in
            guard let self = self, self.generation == gen, self.initPhase == .sendingHandshake else { return }
            self.journal.log(
                component: "BLE",
                severity: .info,
                code: "INIT_HANDSHAKE_ENQUEUED",
                message: "Encolando \(frames.count) tramas de inicialización",
                fields: ["profile": self.activeProfile.id, "frames": "\(frames.count)"]
            )

            for (index, frame) in frames.enumerated() {
                self.enqueueLocked(
                    kind: .handshake,
                    bytes: frame,
                    maxAgeMs: 5_000,
                    label: "handshake_\(index + 1)",
                    forceWithResponse: true
                )
            }

            // Wait up to 3.5 s for handshake writes to dispatch/acknowledge; never hang forever.
            self.armInitTimeoutLocked(expectedPhase: .sendingHandshake, generation: gen, delaySeconds: 3.5) { [weak self] in
                guard let self = self else { return }
                self.journal.log(
                    component: "BLE",
                    severity: .warn,
                    code: "INIT_HANDSHAKE_TIMEOUT",
                    message: "Inicialización completada tras espera de confirmación de handshake"
                )
                self.pendingHandshakeCommandIds.removeAll()
                self.completeInitializationLocked(reason: "handshake_timeout_parcial")
            }
        }

        handshakeDelayTimer?.cancel(); handshakeDelayTimer = nil
        if requiresSettle {
            // Documented 300 ms FFE0 settle wait matching Android 2.5.3 before sending 2A auth frames.
            let delayTimer = DispatchSource.makeTimerSource(queue: bleQueue)
            delayTimer.schedule(deadline: .now() + .milliseconds(300))
            delayTimer.setEventHandler { [weak self] in
                guard let self = self else { return }
                self.handshakeDelayTimer?.cancel(); self.handshakeDelayTimer = nil
                dispatchFrames()
            }
            handshakeDelayTimer = delayTimer
            delayTimer.resume()
        } else {
            dispatchFrames()
        }
    }

    private func handleHandshakeProgressLocked(completedCommandId: UInt64) {
        guard initPhase == .sendingHandshake, pendingHandshakeCommandIds.remove(completedCommandId) != nil else { return }
        if pendingHandshakeCommandIds.isEmpty {
            initTimeoutTimer?.cancel(); initTimeoutTimer = nil
            // Allow a brief 400 ms settle window for an optional controller notification response.
            setInitPhase(.awaitingHandshakeResponse, detail: "Esperando respuesta opcional del controlador")
            let gen = generation
            handshakeSettleTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: bleQueue)
            timer.schedule(deadline: .now() + .milliseconds(400))
            timer.setEventHandler { [weak self] in
                guard let self = self, self.generation == gen, self.initPhase == .awaitingHandshakeResponse else { return }
                self.completeInitializationLocked(reason: "handshake_enviado_sin_respuesta_notificada")
            }
            handshakeSettleTimer = timer
            timer.resume()
        }
    }

    private func completeInitializationLocked(reason: String) {
        cancelInitTimersLocked()
        reconnectPolicy.onReady(nowMs: Self.nowMs())
        operationState = .idle
        setInitPhase(.ready, detail: "Inicializado (\(reason))")
        updateState(.ready, detail: "\(activeProfile.displayName) • listo")
        let profile = activeProfile
        let masked = peripheral.map { FrameUtils.maskIdentifier($0.identifier.uuidString) } ?? "—"
        journal.log(
            component: "BLE",
            severity: .info,
            code: "BLE_READY",
            message: "Listo con perfil \(profile.id)",
            fields: [
                "maskedId": masked,
                "requestedProfileId": lastSelectionResult?.requestedProfileId ?? "auto",
                "appliedProfileId": profile.id,
                "selectionReason": lastSelectionResult?.appliedReason ?? "—",
                "initReason": reason,
                "writeChar": writeCharacteristic.map { ProtocolRegistry.shortUUID($0.uuid.uuidString) } ?? "—",
                "notifyChar": notifyCharacteristic.map { ProtocolRegistry.shortUUID($0.uuid.uuidString) } ?? "—"
            ]
        )
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didFinishInitialization: profile)
        }
    }

    private func armInitTimeoutLocked(
        expectedPhase: BleInitPhase,
        generation: Int64,
        delaySeconds: Double = 2.5,
        onTimeout: @escaping () -> Void
    ) {
        initTimeoutTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + delaySeconds)
        timer.setEventHandler { [weak self] in
            guard let self = self, self.generation == generation, self.initPhase == expectedPhase else { return }
            onTimeout()
        }
        initTimeoutTimer = timer
        timer.resume()
    }

    private func ensureDispatchLoopLocked() {
        guard dispatchTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(25))
        timer.setEventHandler { [weak self] in self?.tickDispatchLocked() }
        dispatchTimer = timer
        timer.resume()
    }

    private func tickDispatchLocked() {
        guard (state == .ready || (state == .initializing && initPhase == .sendingHandshake)),
              operationState == .idle,
              let p = peripheral,
              let ch = writeCharacteristic else { return }

        guard p.state == .connected else {
            _ = commandQueue.purgePendingOnDisconnect()
            return
        }

        let now = Self.nowMs()
        guard scheduler.canWriteNow(nowMs: now) else { return }
        guard let cmd = commandQueue.dequeueNext(nowMs: now, currentGeneration: generation) else { return }

        // During initialization, only allow handshake frames to go out.
        if state == .initializing && cmd.kind != .handshake {
            commandQueue.enqueue(cmd, currentGeneration: generation)
            return
        }

        let supportsWithResp = ch.properties.contains(.write)
        let supportsWithoutResp = ch.properties.contains(.writeWithoutResponse)
        let wantsWithResponse = cmd.requiresResponse ?? cmd.kind.isControlCommand
        let useWithResponse = supportsWithResp && (wantsWithResponse || !supportsWithoutResp)

        if !useWithResponse && !p.canSendWriteWithoutResponse {
            commandQueue.enqueue(cmd, currentGeneration: generation)
            return
        }

        let writeType: CBCharacteristicWriteType = useWithResponse ? .withResponse : .withoutResponse
        let hex = FrameUtils.toHexString(cmd.bytes)
        commandQueue.recordSent(hex: hex, withResponse: useWithResponse)

        if cmd.kind.isControlCommand || cmd.kind == .handshake {
            journal.log(
                component: "BLE",
                severity: .info,
                code: "WRITE_SENT",
                message: "\(cmd.kind.rawValue) (\(useWithResponse ? "withResponse" : "withoutResponse"))",
                fields: [
                    "commandId": "\(cmd.id)",
                    "char": ProtocolRegistry.shortUUID(ch.uuid.uuidString),
                    "writeType": useWithResponse ? "withResponse" : "withoutResponse",
                    "profile": activeProfile.id,
                    "hex": hex
                ]
            )
        }

        p.writeValue(Data(cmd.bytes), for: ch, type: writeType)

        if useWithResponse {
            operationState = .inFlightWithResponse(commandId: cmd.id, generation: generation, sentAtMs: now)
            armWriteTimeoutLocked(commandId: cmd.id, generation: generation)
        } else {
            // Write-without-response is NEVER counted as GATT confirmation!
            scheduler.recordWriteSuccess(nowMs: now, latencyMs: 0)
            if cmd.kind == .handshake {
                handleHandshakeProgressLocked(completedCommandId: cmd.id)
            }
        }
    }

    private func armWriteTimeoutLocked(commandId: UInt64, generation: Int64) {
        writeTimeoutTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + .milliseconds(1_500))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            guard case .inFlightWithResponse(let activeId, let activeGen, _) = self.operationState,
                  activeId == commandId, activeGen == generation else { return }

            let shouldIsolate = self.scheduler.recordWriteFailure(nowMs: Self.nowMs(), isTimeout: true)
            self.commandQueue.recordFailed(rollbackSent: true)
            self.commandQueue.recordTimeout()

            if !shouldIsolate {
                // Android 2.5.3 parity: absorb 1-2 isolated timeouts by slowing cadence instead of tearing down BLE.
                self.pendingTimedOutWithResponseCallbacks += 1
                self.operationState = .idle
                self.journal.log(
                    component: "BLE",
                    severity: .warn,
                    code: "WRITE_TIMEOUT_DEGRADED_CADENCE",
                    message: "Timeout aislado; manteniendo sesión y ralentizando cadencia BLE",
                    fields: [
                        "commandId": "\(commandId)",
                        "cause": "write_with_response_timeout_1500ms",
                        "cadenceMs": "\(self.scheduler.adaptiveCadenceMs)",
                        "pendingAmbiguous": "\(self.pendingTimedOutWithResponseCallbacks)"
                    ]
                )
                return
            }

            self.operationState = .timedOutAmbiguous(commandId: commandId, generation: generation)
            self.commandQueue.recordAmbiguousSessionIsolation()
            self.generation += 1
            self.pendingTimedOutWithResponseCallbacks = 0
            self.operationState = .isolating(reason: "ambiguous_write_timeout")
            self.setInitPhase(.failed, detail: "Timeout ambiguo de escritura")
            self.updateState(.degraded, detail: "Timeout ambiguo; aislando sesión BLE")
            let purged = self.commandQueue.purgePendingOnDisconnect()
            self.journal.log(
                component: "BLE",
                severity: .error,
                code: "WRITE_TIMEOUT_AMBIGUOUS_ISOLATE",
                message: "Aislando sesión BLE tras timeouts consecutivos para evitar confirmar órdenes con callback tardío",
                fields: [
                    "commandId": "\(commandId)",
                    "newGeneration": "\(self.generation)",
                    "cause": "write_with_response_timeout_1500ms",
                    "purgedFrames": "\(purged)"
                ]
            )
            self.cancelInitTimersLocked()
            if let p = self.peripheral {
                self.central.cancelPeripheralConnection(p)
            }
        }
        writeTimeoutTimer = timer
        timer.resume()
    }

    private func cancelInitTimersLocked() {
        handshakeDelayTimer?.cancel(); handshakeDelayTimer = nil
        initTimeoutTimer?.cancel(); initTimeoutTimer = nil
        handshakeSettleTimer?.cancel(); handshakeSettleTimer = nil
    }

    private func cancelTimersLocked() {
        dispatchTimer?.cancel(); dispatchTimer = nil
        scanTimer?.cancel(); scanTimer = nil
        scanFallbackTimer?.cancel(); scanFallbackTimer = nil
        connectTimeoutTimer?.cancel(); connectTimeoutTimer = nil
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
        reconnectTimer?.cancel(); reconnectTimer = nil
        writeTimeoutTimer?.cancel(); writeTimeoutTimer = nil
        cancelInitTimersLocked()
    }

    private func setInitPhase(_ phase: BleInitPhase, detail: String) {
        initPhase = phase
        commandQueue.updateSessionMetadata(initPhase: phase)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didChangeInitPhase: phase, detail: detail)
        }
    }

    private func updateState(_ newState: BleConnectionState, detail: String) {
        state = newState
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didChangeState: newState, detail: detail)
        }
    }

    private func publishDiscoveredDevicesLocked() {
        let sorted = discoveredPeripherals.values
            .map { $0.info }
            .sorted { lhs, rhs in
                if lhs.isLikelyLed != rhs.isLikelyLed { return lhs.isLikelyLed && !rhs.isLikelyLed }
                return lhs.rssi > rhs.rssi
            }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didUpdateDiscoveredDevices: sorted)
        }
    }

    private static func describeProperties(_ props: CBCharacteristicProperties) -> [String] {
        var list: [String] = []
        if props.contains(.read) { list.append("read") }
        if props.contains(.write) { list.append("write") }
        if props.contains(.writeWithoutResponse) { list.append("writeWithoutResponse") }
        if props.contains(.notify) { list.append("notify") }
        if props.contains(.indicate) { list.append("indicate") }
        return list
    }

    private static func describeBleError(_ error: Error?) -> (cause: String, domain: String, code: String) {
        guard let nsErr = error as NSError? else {
            return ("desconexion_normal_sin_error", "none", "0")
        }
        var label = ""
        if nsErr.domain == CBErrorDomain, let cbCode = CBError.Code(rawValue: nsErr.code) {
            switch cbCode {
            case .unknown: label = "CBError.unknown"
            case .invalidParameters: label = "CBError.invalidParameters"
            case .invalidHandle: label = "CBError.invalidHandle"
            case .notConnected: label = "CBError.notConnected"
            case .outOfSpace: label = "CBError.outOfSpace"
            case .operationCancelled: label = "CBError.operationCancelled"
            case .connectionTimeout: label = "CBError.connectionTimeout"
            case .peripheralDisconnected: label = "CBError.peripheralDisconnected"
            case .uuidNotAllowed: label = "CBError.uuidNotAllowed"
            case .alreadyAdvertising: label = "CBError.alreadyAdvertising"
            case .connectionFailed: label = "CBError.connectionFailed"
            case .connectionLimitReached: label = "CBError.connectionLimitReached"
            @unknown default: label = "CBError.code_\(nsErr.code)"
            }
        }
        let prefix = label.isEmpty ? "\(nsErr.domain)(\(nsErr.code))" : "\(nsErr.domain)(\(nsErr.code)/\(label))"
        return ("\(prefix): \(nsErr.localizedDescription)", nsErr.domain, "\(nsErr.code)")
    }

    private static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
    }
}

extension CoreBluetoothManager: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            journal.log(component: "BLE", severity: .info, code: "BT_POWERED_ON", message: "CoreBluetooth encendido")
        } else {
            updateState(.disconnected, detail: "Bluetooth no disponible (estado \(central.state.rawValue))")
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rawName = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        let name = rawName ?? "Sin nombre"
        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { ProtocolRegistry.shortUUID($0.uuidString) } ?? []
        let likely = ProtocolRegistry.isLikelyLedDeviceName(name) || advServices.contains("FFE0") || advServices.contains("FFF0")

        // During broad scan fallback, suppress unnamed non-LED beacons (e.g. Apple Continuity noise).
        if isBroadScanActive && rawName == nil && !likely && peripheral.identifier != targetPeripheralId {
            return
        }

        if likely || peripheral.identifier == targetPeripheralId {
            lastPeripheralMaskedId = masked
            commandQueue.updateSessionMetadata(lastPeripheralMaskedId: masked)
        }

        let info = DiscoveredBleDevice(
            id: peripheral.identifier.uuidString,
            maskedId: masked,
            name: name,
            rssi: RSSI.intValue,
            advertisedServices: advServices,
            isLikelyLed: likely
        )
        let isNew = discoveredPeripherals[peripheral.identifier] == nil
        discoveredPeripherals[peripheral.identifier] = (peripheral, info)
        publishDiscoveredDevicesLocked()

        if isNew {
            journal.log(
                component: "BLE",
                severity: .info,
                code: "PERIPHERAL_DISCOVERED",
                message: "Dispositivo encontrado: \(name) (\(masked))",
                fields: [
                    "maskedId": masked,
                    "rssi": "\(RSSI.intValue)",
                    "services": advServices.joined(separator: ","),
                    "likelyLed": "\(likely)",
                    "broadScan": "\(isBroadScanActive)"
                ]
            )
        }

        // NEVER silently connect to the first unknown peripheral!
        // Only auto-connect when it matches the explicitly saved `targetPeripheralId`.
        if let targetId = targetPeripheralId, peripheral.identifier == targetId {
            connectToPeripheralLocked(peripheral, name: name, reason: "objetivo_guardado_coincide")
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectTimeoutTimer?.cancel(); connectTimeoutTimer = nil
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
        usedBroadServiceDiscovery = false
        let connGen = generation
        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        lastPeripheralMaskedId = masked
        commandQueue.updateSessionMetadata(selectedPeripheralMaskedId: masked, lastPeripheralMaskedId: masked)
        updateState(.discovering, detail: "Descubriendo servicios GATT (\(masked))")
        journal.log(component: "BLE", severity: .info, code: "PERIPHERAL_CONNECTED", message: "Conectado; descubriendo servicios", fields: ["maskedId": masked])

        let discTimer = DispatchSource.makeTimerSource(queue: bleQueue)
        discTimer.schedule(deadline: .now() + .seconds(10))
        discTimer.setEventHandler { [weak self] in
            guard let self = self, self.generation == connGen, self.state == .discovering else { return }
            self.discoveryTimeoutTimer?.cancel(); self.discoveryTimeoutTimer = nil
            self.journal.log(
                component: "BLE",
                severity: .warn,
                code: "DISCOVER_SERVICES_TIMEOUT",
                message: "Timeout descubriendo servicios GATT tras 10 s",
                fields: ["maskedId": masked, "cause": "gatt_discovery_timeout_10s"]
            )
            if let p = self.peripheral, p.state != .disconnected {
                self.central.cancelPeripheralConnection(p)
            }
        }
        discoveryTimeoutTimer = discTimer
        discTimer.resume()

        peripheral.discoverServices([CBUUID(string: "FFE0"), CBUUID(string: "FFF0")])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectTimeoutTimer?.cancel(); connectTimeoutTimer = nil
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        let errInfo = Self.describeBleError(error)
        operationState = .idle
        pendingTimedOutWithResponseCallbacks = 0
        _ = commandQueue.purgePendingOnDisconnect()
        updateState(.disconnected, detail: "No se pudo conectar (\(masked))")
        journal.log(
            component: "BLE",
            severity: .warn,
            code: "CONNECT_FAILED",
            message: error?.localizedDescription ?? "Fallo de conexión desconocido",
            fields: [
                "maskedId": masked,
                "cause": errInfo.cause,
                "errorDomain": errInfo.domain,
                "errorCode": errInfo.code
            ]
        )
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if operationState.isInFlight {
            commandQueue.recordFailed(rollbackSent: true)
        }
        generation += 1
        operationState = .idle
        pendingTimedOutWithResponseCallbacks = 0
        setInitPhase(.idle, detail: "Desconectado")
        cancelInitTimersLocked()
        connectTimeoutTimer?.cancel(); connectTimeoutTimer = nil
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
        writeTimeoutTimer?.cancel(); writeTimeoutTimer = nil
        reconnectTimer?.cancel(); reconnectTimer = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        discoveredServiceModels.removeAll()
        pendingCharacteristicServiceIds.removeAll()
        pendingHandshakeCommandIds.removeAll()
        let purged = commandQueue.purgePendingOnDisconnect()
        scheduler.reset()

        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        lastPeripheralMaskedId = masked
        let errInfo = Self.describeBleError(error)
        commandQueue.updateSessionMetadata(lastPeripheralMaskedId: masked, lastDisconnectCause: errInfo.cause)
        let shouldRetry = autoReconnect && desiredPowerOn && targetPeripheralId != nil && !reconnectPolicy.isManualDisconnect && reconnectPolicy.afterFailure(nowMs: Self.nowMs())
        let delayMs = shouldRetry ? reconnectPolicy.nextBackoffMs() : 0
        updateState(.disconnected, detail: shouldRetry ? "Reconectando en \(max(1, delayMs / 1000)) s..." : "Desconectado")
        journal.log(
            component: "BLE",
            severity: error == nil ? .info : .warn,
            code: "PERIPHERAL_DISCONNECTED",
            message: error?.localizedDescription ?? "Desconexión normal",
            fields: [
                "maskedId": masked,
                "willRetry": "\(shouldRetry)",
                "cause": errInfo.cause,
                "errorDomain": errInfo.domain,
                "errorCode": errInfo.code,
                "purgedFrames": "\(purged)",
                "backoffMs": "\(delayMs)"
            ]
        )
        if shouldRetry {
            let timer = DispatchSource.makeTimerSource(queue: bleQueue)
            timer.schedule(deadline: .now() + .milliseconds(Int(delayMs)))
            timer.setEventHandler { [weak self] in
                guard let self = self else { return }
                self.reconnectTimer?.cancel(); self.reconnectTimer = nil
                guard self.reconnectPolicy.canAttempt(nowMs: Self.nowMs()) else { return }
                self.beginScanLocked(reason: "reconexion_automatica_objetivo")
            }
            reconnectTimer = timer
            timer.resume()
        }
    }
}

extension CoreBluetoothManager: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if error == nil && (peripheral.services?.isEmpty ?? true) && !usedBroadServiceDiscovery {
            usedBroadServiceDiscovery = true
            journal.log(
                component: "BLE",
                severity: .info,
                code: "DISCOVER_SERVICES_FALLBACK_ALL",
                message: "Sin servicios FFE0/FFF0 en filtro inicial; descubriendo todos los servicios GATT"
            )
            peripheral.discoverServices(nil)
            return
        }
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil
            let errInfo = Self.describeBleError(error)
            setInitPhase(.failed, detail: "Error descubriendo servicios")
            updateState(.degraded, detail: error?.localizedDescription ?? "No se encontraron servicios compatibles")
            journal.log(
                component: "BLE",
                severity: .error,
                code: "DISCOVER_SERVICES_ERROR",
                message: error?.localizedDescription ?? "Servicios vacíos",
                fields: ["cause": errInfo.cause, "errorDomain": errInfo.domain, "errorCode": errInfo.code]
            )
            return
        }

        discoveredServiceModels.removeAll()
        pendingCharacteristicServiceIds = Set(services.map { $0.uuid.uuidString.uppercased() })

        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let svcKey = service.uuid.uuidString.uppercased()
        pendingCharacteristicServiceIds.remove(svcKey)

        let charModels: [DiscoveredGattCharacteristic]
        if error == nil, let chars = service.characteristics {
            charModels = chars.map { ch in
                DiscoveredGattCharacteristic(
                    uuid: ch.uuid.uuidString,
                    properties: Self.describeProperties(ch.properties)
                )
            }
        } else {
            charModels = []
            let errInfo = Self.describeBleError(error)
            journal.log(
                component: "BLE",
                severity: .warn,
                code: "DISCOVER_CHARS_ERROR",
                message: error?.localizedDescription ?? "Error descubriendo características",
                fields: [
                    "service": ProtocolRegistry.shortUUID(svcKey),
                    "cause": errInfo.cause,
                    "errorDomain": errInfo.domain,
                    "errorCode": errInfo.code
                ]
            )
        }

        discoveredServiceModels.append(DiscoveredGattService(uuid: service.uuid.uuidString, characteristics: charModels))

        // Wait until ALL discovered services finish reporting their characteristics.
        guard pendingCharacteristicServiceIds.isEmpty else { return }
        discoveryTimeoutTimer?.cancel(); discoveryTimeoutTimer = nil

        let summary = discoveredServiceModels.map { svc -> String in
            let cs = svc.characteristics.map { "\(ProtocolRegistry.shortUUID($0.uuid))[\($0.properties.joined(separator: ","))]" }.joined(separator: ";")
            return "\(ProtocolRegistry.shortUUID(svc.uuid))={\(cs)}"
        }.joined(separator: " | ")

        journal.log(
            component: "BLE",
            severity: .info,
            code: "GATT_DISCOVERED",
            message: "Servicios y características descubiertos",
            fields: [
                "maskedId": FrameUtils.maskIdentifier(peripheral.identifier.uuidString),
                "gatt": summary
            ]
        )

        applyProfileAndBeginInitializationLocked(peripheral: peripheral, services: discoveredServiceModels)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let shortChar = ProtocolRegistry.shortUUID(characteristic.uuid.uuidString)
        guard initPhase == .enablingNotifications,
              let expected = expectedNotifyEnableCharUUID,
              ProtocolRegistry.uuidMatches(expected, characteristic.uuid.uuidString) else {
            return
        }
        expectedNotifyEnableCharUUID = nil
        initTimeoutTimer?.cancel(); initTimeoutTimer = nil

        if let error = error {
            let errInfo = Self.describeBleError(error)
            journal.log(
                component: "BLE",
                severity: .warn,
                code: "NOTIFY_ENABLE_FAILED",
                message: "Error activando notificaciones en \(shortChar): \(error.localizedDescription)",
                fields: ["char": shortChar, "cause": errInfo.cause, "errorDomain": errInfo.domain, "errorCode": errInfo.code]
            )
        } else {
            journal.log(
                component: "BLE",
                severity: .info,
                code: "NOTIFY_STATE_UPDATED",
                message: "Notificaciones \(characteristic.isNotifying ? "activas" : "inactivas") en \(shortChar)",
                fields: ["char": shortChar, "isNotifying": "\(characteristic.isNotifying)"]
            )
        }
        beginHandshakeLocked()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        let bytes = [UInt8](data)
        let hex = FrameUtils.toHexString(bytes)
        let shortChar = ProtocolRegistry.shortUUID(characteristic.uuid.uuidString)
        commandQueue.recordControllerResponse(hex: hex)
        journal.log(
            component: "BLE",
            severity: .info,
            code: "CONTROLLER_RESPONSE",
            message: "Notificación recibida de \(shortChar): \(hex)",
            fields: ["char": shortChar, "hex": hex, "length": "\(bytes.count)"]
        )
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didReceiveControllerResponse: hex)
        }
        if initPhase == .awaitingHandshakeResponse {
            completeInitializationLocked(reason: "respuesta_handshake_recibida")
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        // Absorb late FIFO callbacks belonging to prior isolated/timed-out writes before matching active command.
        if pendingTimedOutWithResponseCallbacks > 0 {
            pendingTimedOutWithResponseCallbacks -= 1
            commandQueue.recordStaleCallbackIgnored()
            journal.log(
                component: "BLE",
                severity: .warn,
                code: "STALE_GATT_CALLBACK_IGNORED",
                message: "Confirmación atrasada absorbida tras timeout previo",
                fields: ["remainingAmbiguous": "\(pendingTimedOutWithResponseCallbacks)"]
            )
            return
        }
        writeTimeoutTimer?.cancel(); writeTimeoutTimer = nil
        guard case .inFlightWithResponse(let cmdId, let cmdGen, let sentAtMs) = operationState,
              cmdGen == generation else {
            commandQueue.recordStaleCallbackIgnored()
            journal.log(component: "BLE", severity: .warn, code: "STALE_GATT_CALLBACK_IGNORED", message: "Confirmación atrasada ignorada")
            return
        }
        operationState = .idle
        let now = Self.nowMs()
        let latency = max(0, now - sentAtMs)
        let shortChar = ProtocolRegistry.shortUUID(characteristic.uuid.uuidString)

        if let error = error {
            let errInfo = Self.describeBleError(error)
            commandQueue.recordFailed(rollbackSent: true)
            let shouldIsolate = scheduler.recordWriteFailure(nowMs: now, isTimeout: false)
            journal.log(
                component: "BLE",
                severity: .warn,
                code: "WRITE_FAILED",
                message: error.localizedDescription,
                fields: [
                    "commandId": "\(cmdId)",
                    "char": shortChar,
                    "cause": errInfo.cause,
                    "errorDomain": errInfo.domain,
                    "errorCode": errInfo.code
                ]
            )
            if shouldIsolate {
                generation += 1
                pendingTimedOutWithResponseCallbacks = 0
                operationState = .isolating(reason: "consecutive_write_failures")
                setInitPhase(.failed, detail: "Sesión degradada tras fallos consecutivos")
                updateState(.degraded, detail: "Sesión BLE degradada; reconectando")
                let purged = commandQueue.purgePendingOnDisconnect()
                cancelInitTimersLocked()
                journal.log(
                    component: "BLE",
                    severity: .error,
                    code: "SESSION_DEGRADED",
                    message: "Sesión BLE degradada tras 5 fallos consecutivos de escritura; aislando conexión",
                    fields: ["cause": errInfo.cause, "purgedFrames": "\(purged)"]
                )
                central.cancelPeripheralConnection(peripheral)
                return
            }
            handleHandshakeProgressLocked(completedCommandId: cmdId)
        } else {
            commandQueue.recordGattConfirmed()
            scheduler.recordWriteSuccess(nowMs: now, latencyMs: latency)
            journal.log(
                component: "BLE",
                severity: .info,
                code: "WRITE_GATT_CONFIRMED",
                message: "Confirmación GATT recibida (no equivale a cambio físico LED)",
                fields: ["commandId": "\(cmdId)", "char": shortChar, "latencyMs": "\(latency)"]
            )
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.delegate?.bleManager(self, didConfirmWrite: cmdId, latencyMs: latency)
            }
            handleHandshakeProgressLocked(completedCommandId: cmdId)
        }
    }
}
#endif
