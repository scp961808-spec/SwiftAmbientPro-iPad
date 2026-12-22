# Matriz de resultados e informe de pruebas — v1.0.1 (Build 2)

Estados explícitos según etapa real:
- **Implementación:** código escrito en el proyecto.
- **Compilación:** compilado por `swiftc`/`xcodebuild` para iPadOS ARM64.
- **Pruebas automatizadas:** ejecutadas y aprobadas por runner real.
- **Verificación física:** comprobada en iPad Air 2 / iPad Air 3 + módulo `LEDBLE` en Suzuki Swift detenido.

| # | Área / Corrección | Implementación | Compilación ARM64 | Pruebas automatizadas | Verificación física | Nota |
|---|---|---|---|---|---|---|
| 1 | Exportación por streaming 64 KB (hasta 50 MB) | **SÍ** (`DiagnosticExporter.swift`, `EventJournal.swift`) | NO EJECUTADO (sin macOS/Xcode) | **APROBADO** (simulación Python 50 MB en streaming + `testzip()`) / NO EJECUTADO (`swift test`) | PENDIENTE | Requiere `swift test` en macOS/GitHub Actions |
| 2 | Micrófono con pool reutilizable y cola acotada | **SÍ** (`MicrophoneCaptureManager.swift`) | NO EJECUTADO | NO EJECUTADO (`swift test`) | PENDIENTE | Probar interrupciones y cambios de ruta en iPad |
| 3 | 8 contadores BLE separados (sin-respuesta ≠ GATT ACK) | **SÍ** (`BleModels.swift`, `BleCommandQueue.swift`, `ManualTestView.swift`) | NO EJECUTADO | NO EJECUTADO (`V101RegressionTests`) | PENDIENTE | Confirmar color físico desde botón manual |
| 4 | Aislamiento por timeout ambiguo y callbacks atrasados | **SÍ** (`BleOperationState`, `CoreBluetoothManager.swift`) | NO EJECUTADO | NO EJECUTADO (`BleSchedulerTests`, `V101RegressionTests`) | PENDIENTE | Verificar reconexión sin destellos |
| 5 | Diagnóstico musical agregado (sin PCM) | **SÍ** (`MusicDiagnosticsAggregator.swift`) | NO EJECUTADO | NO EJECUTADO (`V101RegressionTests`) | PENDIENTE | Validar ruido cabina motor apagado/encendido |
| 6 | Protección térmica activa con histéresis (20 s) | **SÍ** (`ThermalController.swift`) | NO EJECUTADO | NO EJECUTADO (`V101RegressionTests`) | PENDIENTE | Validar recuperación paso a paso |
| 7 | Detección A8X (Air 2) / A12 (Air 3) respetando límites BLE | **SÍ** (`DeviceProfile.swift`) | NO EJECUTADO | NO EJECUTADO (`V101RegressionTests`) | PENDIENTE | Ambos mantienen `minWriteGapMs = 50 ms` |
| 8 | Workflow CI macOS + `.ipa` ARM64 | **SÍ** (`.github/workflows/ios-build.yml`) | **BLOQUEADO EN SANDBOX** (Linux Debian 12 `x86_64`) | N/A | PENDIENTE | Ejecutar workflow en GitHub Actions `macos-14` |

## Bloqueo explícito de compilación
Este entorno es Debian GNU/Linux 12 (`x86_64`) sin macOS, Xcode, SDK de iPadOS ni Swift toolchain. **No se generó ni falsificó ningún binario `.ipa`.**
Para compilar y obtener el `.ipa` ARM64 instalable mediante TrollStore, sube el repositorio a GitHub y ejecuta el workflow `iOS Build & Test (Swift Ambient Pro iPad)` en `macos-14` (o ejecuta `xcodegen generate && swift test && xcodebuild ...` en un Mac).
