# Guía de análisis de diagnósticos para futuras versiones

Cuando importes un archivo `swift-ipad-diagnostico-AAAA-MM-DD-buildNNN.zip`:

1. **Verificar origen:** revisa `device_build.json` (`syntheticData` debe ser `false` para pruebas reales).
2. **Revisar incidencias:** inspecciona `incidents.json` buscando `WRITE_TIMEOUT`, `SESSION_DEGRADED`, `MIC_PERMISSION_DENIED`, `AUDIO_INTERRUPTED` y `PREVIOUS_SESSION_UNCLEAN`.
3. **Evaluar BLE:** en `metrics.json`, compara `generated`, `queued`, `deduped`, `sent`, `acceptedByCoreBluetooth`, `confirmedByGatt` y `bleWriteLatency` (`p50Ms`/`p95Ms`/`p99Ms`). Relaciona cualquier salto con `CoreBluetoothManager.swift` y `PredictiveBleScheduler.swift`.
4. **Evaluar Audio DSP:** revisa `audioDspLatency` y `droppedEvents`. Si hay saturación o falsos disparos por ruido de motor, ajusta `inputGain` / `noiseGateMultiplier` o la frecuencia de corte en `DspPipeline.swift`.
5. **Comparar versiones:** solo atribuye mejoras en `comparison.json` cuando ambas sesiones se ejecutaron en condiciones equivalentes (mismo volumen, motor encendido/apagado, mismo modo).
6. **Ciclo de cambio seguro:** propone pruebas de regresión en `Tests/SwiftAmbientCoreTests/`, implementa el cambio mínimo, ejecuta `swift test` y documenta el antes/después en `CHANGELOG.md`. **Nunca** apliques modificaciones automáticas sin revisión humana.
