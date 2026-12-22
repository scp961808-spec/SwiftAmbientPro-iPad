# Changelog — Swift Ambient Pro iPad Edition

## [1.0.1] - 2026-12-22 (Build 2)

### Correcciones tras auditoría independiente
1. **Exportación de diagnósticos por streaming real (`DiagnosticExporter.swift`, `EventJournal.swift`):**
   - Sustituye `Data(contentsOf:)` por lectura y escritura en chunks fijos de 64 KB.
   - Usa directorio temporal de staging y reemplazo atómico del ZIP (limpieza automática ante errores).
   - `snapshotExportManifest()` toma lista y offset O(1) para no bloquear nuevas escrituras durante la exportación.
   - `PureSwiftZipWriter.writeArchiveStreaming` calcula CRC-32 y escribe entradas por streaming sin cargar 50 MB en RAM.
2. **Procesamiento de micrófono acotado (`MicrophoneCaptureManager.swift`):**
   - Pool preasignado de buffers reutilizables (`maxPendingSlots = 2` en A8X, `3` en A12) sin asignaciones por callback.
   - Cola acotada que descarta frames atrasados e incrementa `framesDropped`.
   - Cancelación por generación al detener modo música, más manejo de interrupciones (`.began`/`.ended` con `.shouldResume`) y cambios de ruta.
3. **Confirmaciones Bluetooth separadas (`BleModels.swift`, `BleCommandQueue.swift`, `CoreBluetoothManager.swift`, `ManualTestView.swift`):**
   - 8 contadores explícitos: `generated`, `queued`, `sent`, `writesWithoutResponse`, `confirmedByGatt`, `failed`, `timeouts` y `manualPhysicalConfirmations`.
   - `writesWithoutResponse` **nunca** incrementa `confirmedByGatt`.
4. **Máquina de estados y callbacks atrasados (`BleOperationState`):**
   - Aislamiento inmediato de sesión cuando un `withResponse` expira (`WRITE_TIMEOUT_AMBIGUOUS_ISOLATE`), incrementando `generation`.
   - Callbacks atrasados de generaciones anteriores se descartan y contabilizan en `staleCallbacksIgnored`.
5. **Diagnóstico musical agregado (`MusicDiagnosticsAggregator.swift`):**
   - Registra bandas (`bass`, `lowMid`, `mid`, `high`), BPM/confianza, transitorios, golpes de bajo, color, motivo del cambio, ruido estimado, latencia DSP/BLE y frames descartados. Sin PCM ni grabaciones.
6. **Protección térmica activa (`ThermalController.swift`):**
   - Perfiles Normal / Moderado / Grave / Crítico con histéresis de 20 s y recuperación progresiva paso a paso.
   - En estado Crítico suspende temporalmente el DSP musical y mantiene color estático seguro.
7. **Detección automática de hardware (`DeviceProfile.swift`):**
   - Perfiles `A8X` (iPad Air 2, FFT 1024, 2 slots) y `A12` (iPad Air 3, FFT 2048, 3 slots), ambos respetando los límites físicos de `LEDBLE` (`minWriteGapMs = 50 ms`).
8. **CI macOS (`.github/workflows/ios-build.yml`):**
   - Workflow de GitHub Actions (`macos-14`) para ejecutar `swift test`, `xcodegen generate`, compilar ARM64 Release y empaquetar `.ipa` con SHA-256.

## [1.0.0] - 2026-12-22 (Build 1)
- Port inicial desde Swift Ambient Pro Android 2.5.3.
