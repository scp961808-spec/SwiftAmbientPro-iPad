import Foundation

public struct DiagnosticExportResult: Equatable {
    public let zipURL: URL
    public let eventCount: Int64
    public let errorCount: Int64
    public let byteSize: Int64
    public let scopeLabel: String
}

public enum DiagnosticExportError: Error, LocalizedError {
    case alreadyInProgress
    case ioFailure(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            return "Ya hay una exportación de diagnóstico en curso."
        case .ioFailure(let reason):
            return "Error al exportar diagnóstico: \(reason)"
        }
    }
}

/// True streaming, bounded-memory, single-flight, atomic ZIP exporter (v1.0.1).
/// - Reads NDJSON in fixed 64 KB chunks (handles 50 MB+ histories without loading full files in RAM).
/// - Writes output ZIP directly to a temporary file via streaming 64 KB buffers.
/// - Releases EventJournal writer lock immediately after taking an O(1) manifest snapshot.
public final class DiagnosticExporter {
    private static let chunkSize = 64 * 1024
    private let lock = NSLock()
    private var inProgress = false

    public init() {}

    public func export(
        journal: EventJournal,
        settings: AppSettings,
        deviceBuild: DeviceBuildInfo,
        bleTelemetry: BleTelemetryCounters,
        bleLatency: LatencyStats,
        audioLatency: LatencyStats,
        modeUsageSeconds: [String: Double],
        outputDirectory: URL,
        onlyLastSession: Bool = false
    ) throws -> DiagnosticExportResult {
        lock.lock()
        if inProgress {
            lock.unlock()
            throw DiagnosticExportError.alreadyInProgress
        }
        inProgress = true
        lock.unlock()

        defer {
            lock.lock()
            inProgress = false
            lock.unlock()
        }

        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let stageDir = outputDirectory.appendingPathComponent(".export-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        dateFmt.timeZone = TimeZone(secondsFromGMT: 0)
        let dateStr = dateFmt.string(from: Date())
        let buildPadded = String(format: "%03d", Int(deviceBuild.buildNumber) ?? 4)
        let zipName = "swift-ipad-diagnostico-\(dateStr)-build\(buildPadded).zip"
        let finalURL = outputDirectory.appendingPathComponent(zipName)
        let tempZipURL = outputDirectory.appendingPathComponent(zipName + ".tmp")
        try? fm.removeItem(at: tempZipURL)

        let stagedEventsURL = stageDir.appendingPathComponent("events.ndjson")
        fm.createFile(atPath: stagedEventsURL.path, contents: nil)
        guard let eventsOut = try? FileHandle(forWritingTo: stagedEventsURL) else {
            throw DiagnosticExportError.ioFailure("No se pudo crear buffer temporal de eventos.")
        }

        // Non-blocking snapshot: writer keeps accepting new events immediately after this line.
        let manifest = journal.snapshotExportManifest()
        let decoder = JSONDecoder()

        var totalEvents: Int64 = 0
        var errorCount: Int64 = 0
        var bySeverity: [String: Int64] = [:]
        var byComponent: [String: Int64] = [:]
        var incidents: [IncidentRecord] = []
        var corruptLines = 0

        func processLine(_ lineData: Data) {
            guard !lineData.isEmpty else { return }
            guard let ev = try? decoder.decode(DiagnosticEvent.self, from: lineData) else {
                corruptLines += 1
                return
            }
            if onlyLastSession && ev.sessionId != journal.sessionId { return }
            try? eventsOut.write(contentsOf: lineData)
            try? eventsOut.write(contentsOf: Data([0x0A]))

            totalEvents += 1
            bySeverity[ev.severity.rawValue, default: 0] += 1
            byComponent[ev.component, default: 0] += 1
            if ev.severity == .error || ev.severity == .fatal { errorCount += 1 }
            if ev.severity == .warn || ev.severity == .error || ev.severity == .fatal {
                if incidents.count >= 120 { incidents.removeFirst() }
                let resolvedCause: String
                if let cause = ev.fields["cause"], !cause.isEmpty {
                    resolvedCause = cause
                } else if let domain = ev.fields["errorDomain"], !domain.isEmpty {
                    let code = ev.fields["errorCode"] ?? "?"
                    resolvedCause = "\(domain)(\(code))"
                } else if let reason = ev.fields["reason"], !reason.isEmpty {
                    resolvedCause = reason
                } else {
                    resolvedCause = "desconocida"
                }
                incidents.append(
                    IncidentRecord(
                        timestampUtc: ev.timestampUtc,
                        sessionId: ev.sessionId,
                        severity: ev.severity,
                        component: ev.component,
                        code: ev.code,
                        message: ev.message,
                        knownCause: resolvedCause
                    )
                )
            }
        }

        func streamFile(at url: URL, maxBytes: UInt64?) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            var remaining = maxBytes ?? UInt64.max
            var carryover = Data()

            while remaining > 0 {
                let toRead = Int(min(UInt64(Self.chunkSize), remaining))
                guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                remaining -= UInt64(chunk.count)
                carryover.append(chunk)

                while let nl = carryover.firstIndex(of: 0x0A) {
                    let line = carryover.subdata(in: carryover.startIndex..<nl)
                    processLine(line)
                    carryover.removeSubrange(carryover.startIndex...nl)
                }
            }
            if !carryover.isEmpty {
                processLine(carryover)
            }
        }

        for url in manifest.rotatedFiles {
            streamFile(at: url, maxBytes: nil)
        }
        if manifest.activeFileBytesSnapshot > 0 {
            streamFile(at: manifest.activeFileURL, maxBytes: manifest.activeFileBytesSnapshot)
        }
        try? eventsOut.close()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let metrics = DiagnosticMetricsSnapshot(
            schemaVersion: 1,
            totalEvents: totalEvents,
            droppedEvents: journal.droppedEventCount,
            bySeverity: bySeverity,
            byComponent: byComponent,
            bleTelemetry: bleTelemetry,
            bleWriteLatency: bleLatency,
            audioDspLatency: audioLatency,
            modeUsageSeconds: modeUsageSeconds,
            missingOrUnavailableMetrics: [
                "cpu_temperature_celsius (no disponible por API pública iPadOS 15)",
                "power_draw_watts (requiere instrumentación externa)",
                "physical_led_color_output (requiere confirmación manual/óptica física)"
            ]
        )

        let scopeLabel = onlyLastSession ? "Última sesión (\(journal.sessionId))" : "Historial disponible"
        let summaryMd = """
        # Resumen de diagnóstico — Swift Ambient Pro iPad Edition v\(deviceBuild.appVersion)

        - **Alcance:** \(scopeLabel)
        - **Versión / Build:** \(deviceBuild.appVersion) (\(deviceBuild.buildNumber))
        - **Dispositivo:** \(deviceBuild.deviceModel) — \(deviceBuild.osVersion) (\(deviceBuild.architecture))
        - **Datos sintéticos:** \(deviceBuild.syntheticData ? "SÍ (DEMO/PRUEBA)" : "No")
        - **Eventos válidos:** \(totalEvents) (corruptos omitidos: \(corruptLines), descartados: \(journal.droppedEventCount))
        - **Errores/Fatales:** \(errorCount)
        - **BLE (contadores separados):** generados=\(bleTelemetry.generated), encolados=\(bleTelemetry.queued), enviados=\(bleTelemetry.sent), sinRespuesta=\(bleTelemetry.writesWithoutResponse), confirmadosGATT=\(bleTelemetry.confirmedByGatt), fallidos=\(bleTelemetry.failed), timeouts=\(bleTelemetry.timeouts), confirmacionesFisicasManuales=\(bleTelemetry.manualPhysicalConfirmations), callbacksAtrasadosIgnorados=\(bleTelemetry.staleCallbacksIgnored)
        - **Aislamientos por timeout ambiguo:** \(bleTelemetry.ambiguousSessionIsolations)
        """

        let comparisonJson = """
        {
          "schemaVersion": 1,
          "currentVersion": "\(deviceBuild.appVersion)",
          "currentBuild": "\(deviceBuild.buildNumber)",
          "comparableHistoryAvailable": false,
          "note": "Solo comparar sesiones equivalentes bajo las mismas condiciones de cabina."
        }
        """

        let readmeMd = """
        # Formato de diagnóstico — Swift Ambient Pro iPad Edition v\(deviceBuild.appVersion)

        Exportación realizada por streaming con buffers de 64 KB y archivos temporales.
        `writesWithoutResponse` nunca se contabiliza como confirmación GATT.
        """

        let stagedFiles: [(String, URL)] = [
            ("events.ndjson", stagedEventsURL),
            ("summary.md", try writeStage(stageDir, "summary.md", Data(summaryMd.utf8))),
            ("metrics.json", try writeStage(stageDir, "metrics.json", (try? encoder.encode(metrics)) ?? Data("{}".utf8))),
            ("settings.json", try writeStage(stageDir, "settings.json", (try? encoder.encode(settings.anonymizedCopy())) ?? Data("{}".utf8))),
            ("incidents.json", try writeStage(stageDir, "incidents.json", (try? encoder.encode(incidents)) ?? Data("[]".utf8))),
            ("device_build.json", try writeStage(stageDir, "device_build.json", (try? encoder.encode(deviceBuild)) ?? Data("{}".utf8))),
            ("comparison.json", try writeStage(stageDir, "comparison.json", Data(comparisonJson.utf8))),
            ("README.md", try writeStage(stageDir, "README.md", Data(readmeMd.utf8)))
        ]

        do {
            let zipBytes = try PureSwiftZipWriter.writeArchiveStreaming(entries: stagedFiles, to: tempZipURL)
            if fm.fileExists(atPath: finalURL.path) {
                _ = try fm.replaceItemAt(finalURL, withItemAt: tempZipURL)
            } else {
                try fm.moveItem(at: tempZipURL, to: finalURL)
            }
            return DiagnosticExportResult(
                zipURL: finalURL,
                eventCount: totalEvents,
                errorCount: errorCount,
                byteSize: zipBytes,
                scopeLabel: scopeLabel
            )
        } catch {
            try? fm.removeItem(at: tempZipURL)
            throw DiagnosticExportError.ioFailure(error.localizedDescription)
        }
    }

    private func writeStage(_ dir: URL, _ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }
}

/// Streaming pure-Swift ZIP writer (method 0 = stored, CRC-32 verified, 64 KB buffer).
enum PureSwiftZipWriter {
    private static let chunkSize = 64 * 1024
    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func computeFileCrc32AndSize(at url: URL) throws -> (crc: UInt32, size: UInt32) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var crc: UInt32 = 0xFFFFFFFF
        var total: UInt64 = 0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            total += UInt64(chunk.count)
            for byte in chunk {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return (crc ^ 0xFFFFFFFF, UInt32(truncatingIfNeeded: total))
    }

    static func writeArchiveStreaming(entries: [(name: String, url: URL)], to outputURL: URL) throws -> Int64 {
        let fm = FileManager.default
        fm.createFile(atPath: outputURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outputURL)
        defer { try? out.close() }

        var centralDir = Data()
        var currentOffset: UInt64 = 0

        func appendLE16(_ d: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 2))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 4))
        }

        for entry in entries {
            let (crc, size) = try computeFileCrc32AndSize(at: entry.url)
            let nameData = Data(entry.name.utf8)
            let offset = UInt32(truncatingIfNeeded: currentOffset)

            var localHeader = Data()
            appendLE32(&localHeader, 0x04034B50)
            appendLE16(&localHeader, 20)
            appendLE16(&localHeader, 0)
            appendLE16(&localHeader, 0)
            appendLE16(&localHeader, 0)
            appendLE16(&localHeader, 0)
            appendLE32(&localHeader, crc)
            appendLE32(&localHeader, size)
            appendLE32(&localHeader, size)
            appendLE16(&localHeader, UInt16(nameData.count))
            appendLE16(&localHeader, 0)
            localHeader.append(nameData)
            try out.write(contentsOf: localHeader)
            currentOffset += UInt64(localHeader.count)

            let reader = try FileHandle(forReadingFrom: entry.url)
            defer { try? reader.close() }
            while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
                currentOffset += UInt64(chunk.count)
            }

            appendLE32(&centralDir, 0x02014B50)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, crc)
            appendLE32(&centralDir, size)
            appendLE32(&centralDir, size)
            appendLE16(&centralDir, UInt16(nameData.count))
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, 0)
            appendLE32(&centralDir, offset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(truncatingIfNeeded: currentOffset)
        let cdSize = UInt32(centralDir.count)
        try out.write(contentsOf: centralDir)
        currentOffset += UInt64(centralDir.count)

        var eocd = Data()
        appendLE32(&eocd, 0x06054B50)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, UInt16(entries.count))
        appendLE16(&eocd, UInt16(entries.count))
        appendLE32(&eocd, cdSize)
        appendLE32(&eocd, cdOffset)
        appendLE16(&eocd, 0)
        try out.write(contentsOf: eocd)
        currentOffset += UInt64(eocd.count)

        return Int64(currentOffset)
    }
}
