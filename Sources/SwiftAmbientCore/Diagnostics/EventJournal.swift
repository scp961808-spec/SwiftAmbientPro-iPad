import Foundation

public struct ExportSnapshotManifest {
    public let rotatedFiles: [URL]
    public let activeFileURL: URL
    public let activeFileBytesSnapshot: UInt64
}

/// Thread-safe, bounded-queue, dedicated-writer NDJSON event journal (v1.0.1).
/// Supports non-blocking O(1) export snapshots so new events keep recording during ZIP streaming.
public final class EventJournal {
    public let directoryURL: URL
    public let sessionId: String
    public let appVersion: String
    public let buildNumber: String
    public var maxTotalBytes: Int64
    public var maxSingleFileBytes: Int64

    private let writerQueue = DispatchQueue(label: "com.swiftambientpro.ipad.eventjournal", qos: .utility)
    private let stateLock = NSLock()
    private var nextEventId: UInt64 = 1
    private var pendingCount: Int = 0
    private let maxPendingEvents = 512
    private var droppedEvents: Int64 = 0
    private var advancedEnabled: Bool = false
    private var advancedExpiresAt: Date?
    private var isSessionCleanlyClosed: Bool = false

    private let encoder = JSONEncoder()
    private let isoFormatter: ISO8601DateFormatter
    private let activeFileURL: URL
    private let sessionMarkerURL: URL

    public init(
        directoryURL: URL,
        sessionId: String = "s-\(Int.random(in: 100000...999999))",
        appVersion: String = "1.0.2",
        buildNumber: String = "4",
        maxTotalBytes: Int64 = 50 * 1024 * 1024,
        maxSingleFileBytes: Int64 = 10 * 1024 * 1024
    ) {
        self.directoryURL = directoryURL
        self.sessionId = sessionId
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.maxTotalBytes = max(128 * 1024, maxTotalBytes)
        self.maxSingleFileBytes = max(64 * 1024, min(maxSingleFileBytes, self.maxTotalBytes))
        self.activeFileURL = directoryURL.appendingPathComponent("events.ndjson")
        self.sessionMarkerURL = directoryURL.appendingPathComponent("active_session.marker")
        self.isoFormatter = ISO8601DateFormatter()
        self.isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        detectUncleanPreviousSession()
        markSessionActive()
    }

    public func setAdvancedDiagnostics(_ enabled: Bool, ttlSeconds: TimeInterval = 1800) {
        stateLock.lock(); defer { stateLock.unlock() }
        advancedEnabled = enabled
        advancedExpiresAt = enabled ? Date().addingTimeInterval(max(60, ttlSeconds)) : nil
    }

    public var isAdvancedActive: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        if !advancedEnabled { return false }
        if let exp = advancedExpiresAt, Date() > exp {
            advancedEnabled = false
            advancedExpiresAt = nil
            return false
        }
        return true
    }

    public var droppedEventCount: Int64 {
        stateLock.lock(); defer { stateLock.unlock() }
        return droppedEvents
    }

    public func log(
        component: String,
        severity: DiagnosticSeverity,
        code: String,
        message: String,
        fields: [String: String] = [:],
        monotonicMs: Int64 = Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
    ) {
        if severity == .info && !isAdvancedActive {
            if code == "WRITE_ACCEPTED" || code == "WRITE_CONFIRMED" || code == "AUDIO_FRAME_SAMPLE" {
                return
            }
            if code == "RGB_QUEUED" {
                let kind = fields["kind"]
                if kind == nil || kind == "RGB" || kind == "BEAT_RGB" {
                    return
                }
            }
        }

        stateLock.lock()
        if pendingCount >= maxPendingEvents && severity != .warn && severity != .error && severity != .fatal {
            droppedEvents += 1
            stateLock.unlock()
            return
        }
        let eventId = nextEventId
        nextEventId += 1
        pendingCount += 1
        let timestamp = isoFormatter.string(from: Date())
        stateLock.unlock()

        let event = DiagnosticEvent(
            schemaVersion: 1,
            sessionId: sessionId,
            eventId: eventId,
            timestampUtc: timestamp,
            monotonicMs: monotonicMs,
            appVersion: appVersion,
            buildNumber: buildNumber,
            component: component,
            severity: severity,
            code: code,
            message: message,
            fields: fields
        )

        writerQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                self.pendingCount = max(0, self.pendingCount - 1)
                self.stateLock.unlock()
            }
            self.appendLine(event)
        }
    }

    public func flush() {
        writerQueue.sync {}
    }

    public func markCleanShutdown(reason: String = "app_exit") {
        stateLock.lock()
        if isSessionCleanlyClosed {
            stateLock.unlock()
            flush()
            return
        }
        isSessionCleanlyClosed = true
        stateLock.unlock()

        log(
            component: "SYSTEM",
            severity: .info,
            code: "SESSION_CLEAN_EXIT",
            message: "Cierre limpio de sesión",
            fields: ["trigger": reason]
        )
        flush()
        try? FileManager.default.removeItem(at: sessionMarkerURL)
    }

    public func markSessionResumed() {
        stateLock.lock()
        guard isSessionCleanlyClosed else {
            stateLock.unlock()
            return
        }
        isSessionCleanlyClosed = false
        stateLock.unlock()

        markSessionActive()
        log(
            component: "SYSTEM",
            severity: .info,
            code: "SESSION_RESUMED",
            message: "Sesión reanudada en primer plano"
        )
    }

    /// Non-blocking snapshot: briefly captures file list and byte offset of active file
    /// so the writer queue stays free while streaming export runs.
    public func snapshotExportManifest() -> ExportSnapshotManifest {
        writerQueue.sync {
            let fm = FileManager.default
            let items = (try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
            let rotated = items
                .filter { $0.lastPathComponent.hasPrefix("events-") && $0.pathExtension == "ndjson" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let activeBytes = UInt64((try? fm.attributesOfItem(atPath: activeFileURL.path)[.size] as? Int64) ?? 0)
            return ExportSnapshotManifest(
                rotatedFiles: rotated,
                activeFileURL: activeFileURL,
                activeFileBytesSnapshot: activeBytes
            )
        }
    }

    public func clearAllLogs() {
        writerQueue.sync {
            let fm = FileManager.default
            if let items = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
                for item in items where item.pathExtension == "ndjson" {
                    try? fm.removeItem(at: item)
                }
            }
            stateLock.lock()
            droppedEvents = 0
            stateLock.unlock()
        }
    }

    private func detectUncleanPreviousSession() {
        if let prevId = try? String(contentsOf: sessionMarkerURL, encoding: .utf8),
           !prevId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            log(
                component: "SYSTEM",
                severity: .warn,
                code: "PREVIOUS_SESSION_UNCLEAN",
                message: "La sesión previa (\(prevId.trimmingCharacters(in: .whitespacesAndNewlines))) no registró cierre limpio",
                fields: ["previousSessionId": prevId.trimmingCharacters(in: .whitespacesAndNewlines)]
            )
        }
    }

    private func markSessionActive() {
        try? sessionId.data(using: .utf8)?.write(to: sessionMarkerURL, options: .atomic)
    }

    private func appendLine(_ event: DiagnosticEvent) {
        guard var line = try? encoder.encode(event) else { return }
        line.append(0x0A)

        let fm = FileManager.default
        rotateIfNeeded(incomingBytes: Int64(line.count))

        if !fm.fileExists(atPath: activeFileURL.path) {
            fm.createFile(atPath: activeFileURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: activeFileURL) {
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
                try handle.close()
            } catch {
                try? handle.close()
            }
        }
    }

    private func rotateIfNeeded(incomingBytes: Int64) {
        let fm = FileManager.default
        let currentSize = (try? fm.attributesOfItem(atPath: activeFileURL.path)[.size] as? Int64) ?? 0
        if currentSize + incomingBytes > maxSingleFileBytes {
            let rotatedName = "events-\(Int(Date().timeIntervalSince1970 * 1000)).ndjson"
            let rotatedURL = directoryURL.appendingPathComponent(rotatedName)
            try? fm.moveItem(at: activeFileURL, to: rotatedURL)
        }

        guard let items = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        var ndjsonFiles = items.filter { $0.lastPathComponent.hasPrefix("events-") && $0.pathExtension == "ndjson" }
        ndjsonFiles.sort { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }

        var total: Int64 = (try? fm.attributesOfItem(atPath: activeFileURL.path)[.size] as? Int64) ?? 0
        for f in ndjsonFiles {
            total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        while total > maxTotalBytes && !ndjsonFiles.isEmpty {
            let oldest = ndjsonFiles.removeFirst()
            let size = Int64((try? oldest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? fm.removeItem(at: oldest)
            total -= size
        }
    }
}
