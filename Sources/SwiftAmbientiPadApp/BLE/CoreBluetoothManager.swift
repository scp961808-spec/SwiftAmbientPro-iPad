#if canImport(CoreBluetooth)
import Foundation
import CoreBluetooth
import SwiftAmbientCore

public protocol CoreBluetoothManagerDelegate: AnyObject {
    func bleManager(_ manager: CoreBluetoothManager, didChangeState state: BleConnectionState, detail: String)
    func bleManager(_ manager: CoreBluetoothManager, didDiscoverPeripheralName name: String, maskedId: String, rssi: Int)
    func bleManager(_ manager: CoreBluetoothManager, didConfirmWrite commandId: UInt64, latencyMs: Int64)
}

/// Native CoreBluetooth transport (v1.0.1) with safe BleOperationState machine.
/// - Never counts write-without-response as GATT confirmation.
/// - Immediately isolates session when a with-response timeout becomes ambiguous.
public final class CoreBluetoothManager: NSObject {
    public weak var delegate: CoreBluetoothManagerDelegate?

    private let bleQueue = DispatchQueue(label: "com.swiftambientpro.ipad.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?

    private let commandQueue = BleCommandQueue()
    private let scheduler = PredictiveBleScheduler(minWriteGapMs: 50, defaultCadenceMs: 100, maxCadenceMs: 350)
    private let reconnectPolicy = ReconnectPolicy()
    private let journal: EventJournal

    private var activeProfile: ProtocolEncoder = ProtocolRegistry.defaultProfile()
    private var state: BleConnectionState = .disconnected
    private var operationState: BleOperationState = .idle
    private var generation: Int64 = 1
    private var nextCommandId: UInt64 = 1
    private var dispatchTimer: DispatchSourceTimer?
    private var scanTimer: DispatchSourceTimer?
    private var writeTimeoutTimer: DispatchSourceTimer?
    private var autoReconnect = true

    public init(journal: EventJournal) {
        self.journal = journal
        super.init()
        self.central = CBCentralManager(delegate: self, queue: bleQueue)
    }

    public var currentState: BleConnectionState { state }
    public var currentProfile: ProtocolEncoder { activeProfile }

    public func setAutoReconnect(_ enabled: Bool) {
        bleQueue.async { self.autoReconnect = enabled }
    }

    public func startScanAndConnect() {
        bleQueue.async {
            guard self.central.state == .poweredOn else {
                self.updateState(.disconnected, detail: "Bluetooth apagado o no autorizado")
                return
            }
            self.reconnectPolicy.begin(nowMs: Self.nowMs())
            self.beginScanLocked()
        }
    }

    public func disconnectManually() {
        bleQueue.async {
            self.reconnectPolicy.pauseByUser()
            self.generation += 1
            self.operationState = .idle
            self.cancelTimersLocked()
            self.central.stopScan()
            self.commandQueue.clearAll()
            if let p = self.peripheral {
                self.central.cancelPeripheralConnection(p)
            }
            self.peripheral = nil
            self.writeCharacteristic = nil
            self.notifyCharacteristic = nil
            self.updateState(.disconnected, detail: "Desconectado por el usuario")
            self.journal.log(component: "BLE", severity: .info, code: "USER_DISCONNECT", message: "Desconexión manual solicitada")
        }
    }

    public func enqueuePower(on: Bool) {
        enqueue(kind: .power, bytes: activeProfile.encodePower(on: on), maxAgeMs: 5_000, label: on ? "power_on" : "power_off")
    }

    public func enqueueRgb(_ rgb: Rgb, isBeat: Bool = false) {
        enqueue(kind: isBeat ? .beatRgb : .rgb, bytes: activeProfile.encodeRgb(rgb), maxAgeMs: 600, label: rgb.hexString)
    }

    public func enqueueBrightness(percent: Int) {
        enqueue(kind: .brightness, bytes: activeProfile.encodeBrightness(percent: percent), maxAgeMs: 3_000, label: "brightness_\(percent)")
    }

    public func recordManualPhysicalConfirmation(note: String) {
        bleQueue.async {
            self.commandQueue.recordManualPhysicalConfirmation(note: note)
            self.journal.log(component: "BLE", severity: .info, code: "PHYSICAL_CONFIRM_MANUAL", message: note)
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

    private func enqueue(kind: BleCommandKind, bytes: [UInt8], maxAgeMs: Int64, label: String) {
        bleQueue.async {
            let cmd = BleCommand(
                id: self.nextCommandId,
                kind: kind,
                bytes: bytes,
                generation: self.generation,
                createdAtMs: Self.nowMs(),
                maxAgeMs: maxAgeMs,
                label: label
            )
            self.nextCommandId += 1
            self.commandQueue.enqueue(cmd, currentGeneration: self.generation)
            self.journal.log(component: "BLE", severity: .info, code: "RGB_QUEUED", message: label, fields: ["kind": kind.rawValue])
            self.ensureDispatchLoopLocked()
        }
    }

    private func beginScanLocked() {
        central.stopScan()
        scanTimer?.cancel()
        updateState(.scanning, detail: "Buscando módulo LEDBLE FFE0...")
        let ffe0 = CBUUID(string: "FFE0")
        let fff0 = CBUUID(string: "FFF0")
        central.scanForPeripherals(withServices: [ffe0, fff0], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        journal.log(component: "BLE", severity: .info, code: "SCAN_START", message: "Escaneo BLE acotado iniciado (FFE0/FFF0)")

        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + .seconds(15))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.state == .scanning else { return }
            self.central.stopScan()
            self.updateState(.disconnected, detail: "Tiempo de búsqueda agotado")
            self.journal.log(component: "BLE", severity: .warn, code: "SCAN_TIMEOUT", message: "Sin controlador LEDBLE tras 15 s")
        }
        scanTimer = timer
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
        guard state == .ready,
              operationState == .idle,
              let p = peripheral,
              let ch = writeCharacteristic else { return }

        let now = Self.nowMs()
        guard scheduler.canWriteNow(nowMs: now) else { return }
        guard let cmd = commandQueue.dequeueNext(nowMs: now, currentGeneration: generation) else { return }

        let supportsWithResp = ch.properties.contains(.write)
        let supportsWithoutResp = ch.properties.contains(.writeWithoutResponse)
        let useWithResponse = supportsWithResp && (cmd.kind.isControlCommand || !supportsWithoutResp)

        if !useWithResponse && !p.canSendWriteWithoutResponse {
            commandQueue.enqueue(cmd, currentGeneration: generation)
            return
        }

        let writeType: CBCharacteristicWriteType = useWithResponse ? .withResponse : .withoutResponse
        commandQueue.recordSent(hex: FrameUtils.toHexString(cmd.bytes), withResponse: useWithResponse)
        p.writeValue(Data(cmd.bytes), for: ch, type: writeType)

        if useWithResponse {
            operationState = .inFlightWithResponse(commandId: cmd.id, generation: generation, sentAtMs: now)
            armWriteTimeoutLocked(commandId: cmd.id, generation: generation)
        } else {
            // Write-without-response is NEVER counted as GATT confirmation!
            scheduler.recordWriteSuccess(nowMs: now, latencyMs: 0)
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

            // CoreBluetooth callbacks do not carry a command ID. An expired with-response write makes
            // any future callback ambiguous, so we MUST isolate this session immediately.
            self.operationState = .timedOutAmbiguous(commandId: commandId, generation: generation)
            self.commandQueue.recordTimeout()
            self.commandQueue.recordAmbiguousSessionIsolation()
            _ = self.scheduler.recordWriteFailure(nowMs: Self.nowMs(), isTimeout: true)
            self.generation += 1
            self.operationState = .isolating(reason: "ambiguous_write_timeout")
            self.updateState(.degraded, detail: "Timeout ambiguo; aislando sesión BLE")
            self.journal.log(
                component: "BLE",
                severity: .error,
                code: "WRITE_TIMEOUT_AMBIGUOUS_ISOLATE",
                message: "Aislando sesión BLE para evitar confirmar órdenes posteriores con callback tardío",
                fields: ["commandId": "\(commandId)", "newGeneration": "\(self.generation)"]
            )
            self.commandQueue.clearAll()
            if let p = self.peripheral {
                self.central.cancelPeripheralConnection(p)
            }
        }
        writeTimeoutTimer = timer
        timer.resume()
    }

    private func cancelTimersLocked() {
        dispatchTimer?.cancel(); dispatchTimer = nil
        scanTimer?.cancel(); scanTimer = nil
        writeTimeoutTimer?.cancel(); writeTimeoutTimer = nil
    }

    private func updateState(_ newState: BleConnectionState, detail: String) {
        state = newState
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didChangeState: newState, detail: detail)
        }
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
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Desconocido"
        let masked = FrameUtils.maskIdentifier(peripheral.identifier.uuidString)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.delegate?.bleManager(self, didDiscoverPeripheralName: name, maskedId: masked, rssi: RSSI.intValue)
        }
        guard ProtocolRegistry.isLikelyLedDeviceName(name) || self.peripheral == nil else { return }
        scanTimer?.cancel(); scanTimer = nil
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        generation += 1
        operationState = .idle
        updateState(.connecting, detail: "Conectando a \(name)")
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        updateState(.discovering, detail: "Descubriendo servicios GATT")
        peripheral.discoverServices([CBUUID(string: "FFE0"), CBUUID(string: "FFF0")])
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        generation += 1
        operationState = .idle
        writeTimeoutTimer?.cancel(); writeTimeoutTimer = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        commandQueue.clearAll()
        scheduler.reset()

        let shouldRetry = autoReconnect && !reconnectPolicy.isManualDisconnect && reconnectPolicy.afterFailure(nowMs: Self.nowMs())
        updateState(.disconnected, detail: shouldRetry ? "Reconectando..." : "Desconectado")
        journal.log(
            component: "BLE",
            severity: error == nil ? .info : .warn,
            code: "PERIPHERAL_DISCONNECTED",
            message: error?.localizedDescription ?? "Desconexión normal"
        )
        if shouldRetry {
            let delayMs = reconnectPolicy.nextBackoffMs()
            bleQueue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs))) { [weak self] in
                guard let self = self, self.reconnectPolicy.canAttempt(nowMs: Self.nowMs()) else { return }
                self.beginScanLocked()
            }
        }
    }
}

extension CoreBluetoothManager: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services, !services.isEmpty else {
            updateState(.degraded, detail: "Error descubriendo servicios")
            return
        }
        let dumps = services.map { DiscoveredGattService(uuid: $0.uuid.uuidString) }
        activeProfile = ProtocolRegistry.selectCandidate(deviceName: peripheral.name, services: dumps)
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars {
            let uuid = ch.uuid.uuidString.uppercased()
            if uuid.contains("FFE1") || uuid.contains("FFF3") {
                if ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse) {
                    writeCharacteristic = ch
                }
            }
            if uuid.contains("FFE1") || uuid.contains("FFF4") {
                if ch.properties.contains(.notify) {
                    notifyCharacteristic = ch
                    peripheral.setNotifyValue(true, for: ch)
                }
            }
        }
        if writeCharacteristic != nil {
            reconnectPolicy.onReady(nowMs: Self.nowMs())
            operationState = .idle
            updateState(.ready, detail: activeProfile.displayName)
            journal.log(component: "BLE", severity: .info, code: "BLE_READY", message: "Listo con perfil \(activeProfile.id)")
            for frame in activeProfile.handshakeFrames() {
                enqueue(kind: .handshake, bytes: frame, maxAgeMs: 4_000, label: "handshake")
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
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
        if let error = error {
            commandQueue.recordFailed()
            _ = scheduler.recordWriteFailure(nowMs: now, isTimeout: false)
            journal.log(component: "BLE", severity: .warn, code: "WRITE_FAILED", message: error.localizedDescription)
        } else {
            commandQueue.recordGattConfirmed()
            scheduler.recordWriteSuccess(nowMs: now, latencyMs: latency)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.delegate?.bleManager(self, didConfirmWrite: cmdId, latencyMs: latency)
            }
        }
    }
}
#endif
