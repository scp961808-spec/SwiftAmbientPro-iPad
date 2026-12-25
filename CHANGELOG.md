# Changelog — Swift Ambient Pro iPad Edition

## [1.0.2] - 2026-12-25 (Build 4)

### Correcciones basadas en el diagnóstico real (`swift-ipad-diagnostico-2026-12-25-build002.zip`)
1. **Eliminación definitiva del bucle de `AUDIO_ROUTE_CHANGE` (`AudioCaptureStateMachine.swift`, `MicrophoneCaptureManager.swift`, `ThreeBandMusicEngine.swift`):**
   - Inspecciona `AVAudioSession.routeChangeReasonKey` y descarta `.categoryChange`, `.override`, `.routeConfigurationChange` y `.noSuitableRouteForCategory` cuando `currentRoute.inputs.first?.uid` no ha cambiado.
   - Reacciona únicamente a cambios físicos reales (`.newDeviceAvailable`, `.oldDeviceUnavailable`) o cambio real de `port.uid`, con *debounce* mínimo de `1.5 s` y verificación de token `captureGeneration`.
   - Configura `AVAudioSession` (`.playAndRecord`, modo `.measurement`, opciones `[.mixWithOthers, .allowBluetooth]`) una sola vez antes de `engine.prepare()` y `engine.start()`, sin reconfigurar dentro de callbacks de ruta.
   - Acumula muestras PCM en staging buffer de tamaño exacto `fftSize` (1024 pts en A8X) para garantizar que `DspPipeline` reciba ventanas completas y actualice `audioDspLatency.sampleCount`.
   - Protege `ThreeBandMusicEngine` con `NSLock` ante llamadas concurrentes `dspQueue` / `@MainActor`.
2. **Escaneo BLE robusto, reconexión acotada y causas exactas (`CoreBluetoothManager.swift`, `ProtocolRegistry.swift`, `ReconnectPolicy.swift`, `BleCommandQueue.swift`, `BleModels.swift`, `DiagnosticExporter.swift`):**
   - Escaneo inicial FFE0/FFF0 con *fallback* automático amplio a los 5 s para controladores/clones (`LEDBLE`, `ELK-BLEDOM`, `Triones`, `QHM-`, `BLEDOM`) que no anuncian `FFE0` en advertising primario, y *fallback* `discoverServices(nil)` tras conectar si el filtro inicial devuelve lista vacía.
   - Guarda y expone `lastPeripheralMaskedId` en telemetría y ajustes.
   - Maneja `didDisconnectPeripheral` con backoff exponencial acotado (1 s, 2 s, 4 s, 8 s, máx. 10 s), limpia `BleOperationState`, purga tramas pendientes obsoletas (`purgePendingOnDisconnect`) y hace rollback de `sent` para que las escrituras fallidas/abortadas nunca se cuenten como enviadas.
   - Registra `NSError` domain/code/descripción exacta en `PERIPHERAL_DISCONNECTED` (y en fallos de conexión/descubrimiento/notificación/escritura) y los refleja en `incidents.json` (`knownCause`).
3. **Cierre limpio de sesión en iPadOS 15 (`EventJournal.swift`, `AppController.swift`, `SwiftAmbientProApp.swift`):**
   - Suscribe `AppController` a `willResignActiveNotification`, `didEnterBackgroundNotification`, `willTerminateNotification` y `didBecomeActiveNotification`, además de `AppDelegate` y `scenePhase`, registrando `SESSION_CLEAN_EXIT` de forma idempotente y ejecutando `flush()` protegido con background task.
   - Reanuda el marcador de sesión (`SESSION_RESUMED`) al volver a primer plano.
4. **Pruebas unitarias y CI:**
   - Nuevas pruebas en `V101RegressionTests.swift`, `V102RegressionTests.swift` y `BleSchedulerTests.swift`.
   - Bump de versión a `1.0.2 (build 4)` en `project.yml`, `AppController.swift`, `DiagnosticModels.swift`, `EventJournal.swift` y `.github/workflows/ios-build.yml`.
5. **Paridad de resiliencia cotejada con Android `2.5.3` (`BleCommandQueue.swift`, `CoreBluetoothManager.swift`, `EventJournal.swift`, `AppController.swift`):**
   - Umbral de **3 timeouts consecutivos / 5 fallos de escritura** antes de aislar la sesión GATT (`WRITE_TIMEOUT_DEGRADED_CADENCE` ralentiza cadencia `+40 ms` hasta `350 ms` en timeouts aislados y absorbe callbacks FIFO atrasados con `pendingTimedOutWithResponseCallbacks`).
   - Timeouts explícitos de **15 s para conexión** (`CONNECT_TIMEOUT`) y **10 s para descubrimiento GATT** (`DISCOVER_SERVICES_TIMEOUT`), más espera de **300 ms** antes del handshake `2A` en controladores `FFE0`.
   - Control de intención de encendido (`desiredPowerOn`), invalidación de tramas RGB obsoletas al cambiar modo (`advanceModeGeneration()` / `dropPendingRgbFrames()`), y *throttle* de `2 s` para `RGB_QUEUED`.
   - Modo compacto de `EventJournal` alineado con Android 2.5.3 (suprime solo `RGB`/`BEAT_RGB`, preserva comandos `POWER`/`BRIGHTNESS`/`HANDSHAKE` y eventos `WARN`/`ERROR`/`FATAL` ante saturación).

## [1.0.2] - 2026-12-22 (Build 3)

### Correcciones basadas en el diagnóstico real (`swift-ipad-diagnostico-2026-12-22-build002.zip`)
1. **Selección explícita de dispositivo y protocolo (`ProtocolRegistry.swift`, `CoreBluetoothManager.swift`, `AppSettings.swift`):**
   - Elimina `|| self.peripheral == nil`, evitando conectarse silenciosamente al primer periférico descubierto.
   - Permite elegir manualmente el controlador desde la lista de escaneo y conserva la selección (`selectedPeripheralId`, anonimizada al exportar diagnósticos).
   - Respeta `preferredProfileId` cuando sus servicios y características con escritura realmente existen en GATT; si no coinciden, reporta el motivo exacto (`PROFILE_MISMATCH`) en la interfaz y el diagnóstico.
   - Corrige la regla de clasificación que enviaba `LEDCAR-00` a `leddmx_7b_v1`; ahora `LEDCAR-00` corresponde únicamente a la familia `ledble_ffe0_v1` y `LEDDMX`/`LEDCAR-01+` a `leddmx_7b_v1`.
   - Permite cambiar manualmente entre perfiles compatibles sin realizar barridos automáticos ni enviar órdenes aleatorias.
2. **Estado de inicialización Bluetooth y callbacks (`BleModels.swift`, `CoreBluetoothManager.swift`):**
   - Añade estado `.initializing` distinto de `.discovering` y `.ready`.
   - Espera a descubrir características de todos los servicios antes de elegir perfil y enlazar características.
   - Implementa `didUpdateNotificationStateFor` y `didUpdateValueFor`, registrando respuestas reales del controlador (`CONTROLLER_RESPONSE`) por separado de las confirmaciones GATT (`WRITE_GATT_CONFIRMED`).
   - Enlaza características y tipo de escritura estrictamente según el perfil y las propiedades descubiertas.
3. **Bucle de reinicios del micrófono (`AudioCaptureStateMachine.swift`, `MicrophoneCaptureManager.swift`):**
   - Corrige el ciclo de 948 `AUDIO_ROUTE_CHANGE`, 474 `MIC_START` y 474 `MIC_STOP` detectado en iPad Air 2 (iPadOS 15.8.8).
   - Serializa `start()`, `stop()`, interrupciones y cambios de ruta en `audioControlQueue`.
   - Ignora cambios de ruta propios (`categoryChange`, `override`, `routeConfigurationChange` sin cambio efectivo de puerto o frecuencia) y aplica ventana de enfriamiento.
   - Bloquea arranques duplicados y callbacks tardíos de `requestRecordPermission` tras `stop()`.
   - Prioriza el micrófono integrado (`builtInMic`) y comprueba llegada de muestras al DSP (`MIC_FIRST_SAMPLE` / `MIC_NO_SAMPLES_WARNING`).
4. **Sincronización post-inicialización y prueba manual (`AppController.swift`, `ManualTestView.swift`, `SettingsDiagnosticsView.swift`, `MainDashboardView.swift`):**
   - Tras completar `.initializing`, sincroniza modo, brillo y color respetando estrictamente el modo Apagado para evitar destellos al reconectar.
   - Añade botón **"No cambió nada"** con contador separado `manualNoChangeReports`, además de confirmación visual manual.
   - Registra dispositivo elegido (enmascarado), servicios/características GATT, perfil solicitado/aplicado y motivo, inicialización, escritura enviada, confirmación GATT y respuesta del controlador.
5. **Pruebas y CI:**
   - Añade `V102RegressionTests.swift` y actualiza `.github/workflows/ios-build.yml` para `1.0.2` (build `3`).
   - Nota: La salida física **no** está verificada hasta probar el IPA compilado en el iPad y controlador reales.

## [1.0.1] - 2026-12-22 (Build 2)
- Exportación por streaming de 64 KB, contadores BLE separados, protección térmica, perfiles A8X/A12 y CI macOS.

## [1.0.0] - 2026-12-22 (Build 1)
- Port inicial desde Swift Ambient Pro Android 2.5.3.
