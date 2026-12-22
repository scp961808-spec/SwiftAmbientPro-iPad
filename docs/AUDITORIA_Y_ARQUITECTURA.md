# Auditoría técnica y decisiones arquitectónicas — v1.0.0

## 1. Verificación independiente de fuentes

| Fuente | Resultado |
|---|---|
| `SwiftAmbientPro-2.5.3-Source.zip` | SHA-256 exacto confirmado: `7647d71ec09adfe6e92e4aa988882930d3eda4319a212efaafb4716bc1c24b57` (5,837,542 bytes) |
| `swift-ambient-diagnostico-completo.zip` | 24,953 eventos válidos en `events.ndjson` (11,170,687 bytes), **0 líneas corruptas** |
| `WRITE_ACCEPTED` / `WRITE_CONFIRMED` | 9,102 / 9,101 (**99.99 %** de confirmación GATT histórica en Android) |
| Ruido BLE en logs Android | `WRITE_ACCEPTED` (9,102) + `WRITE_CONFIRMED` (9,101) + `RGB_QUEUED` (3,042) = **21,245 eventos (85.14 %)** |
| `AI_STATUS` (YAMNet) | 1,082 registros históricos; eliminado en iPad v1.0.0 (solo DSP) |
| Timeouts históricos Android | 5 `WRITE_TIMEOUT` → 5 `SESSION_DEGRADED` prematuros con `fallos=1, status=-2` |

> **Nota:** los datos anteriores pertenecen al diagnóstico histórico en **Samsung Galaxy S24+ (Android 17)**, no a mediciones en el iPad Air 2.

## 2. Correcciones arquitectónicas aplicadas en iPad v1.0.0

1. **Exportación ZIP no bloqueante:** Android 2.5.2 invocaba `exportDiagnosticZip()` síncronamente en el hilo principal (~3.45 s × 5 exportaciones → ANR). En iPad se ejecuta en `DispatchQueue.global(qos: .utility)` con bloqueo *single-flight*, archivo temporal atómico y escritor ZIP puro en Swift.
2. **Tolerancia a timeouts BLE aislados:** `PredictiveBleScheduler` ralentiza la cadencia (+40 ms hasta 350 ms) ante 1–2 timeouts aislados y solo aísla la sesión tras **3 timeouts consecutivos** (o 5 fallos de escritura).
3. **Modo compacto de diagnóstico por defecto:** `EventJournal` omite `RGB_QUEUED`, `WRITE_ACCEPTED`, `WRITE_CONFIRMED` y `AUDIO_FRAME_SAMPLE` de severidad `INFO` salvo que el usuario active el modo avanzado (con expiración automática a 30 min).
4. **Micrófono exclusivo:** `MicrophoneCaptureManager` usa `AVAudioEngine` con categoría `.record` / `.measurement`, filtro pasa-altas ~75 Hz para vibración de cabina, cero retención de PCM y transición segura a color fijo si falla el micrófono.
5. **Reducción de efectos duplicados:** el catálogo pasó de 60 efectos con múltiples variantes muy similares a **18 efectos diferenciados** que cubren todas las categorías pedidas (aurora, océano, atardecer, respiración, arcoíris lento/pastel/nocturno, degradado temporal, nocturno, Uber discreto, lounge, deportivo, cine y fiesta).
6. **Hardware antiguo (A8X / 2 GB RAM):** UI sin animaciones pesadas ni gráficas en tiempo real por defecto; loop de render separado de la cola BLE (`>= 50 ms` mínimo) y de la captura de audio; lectura de `ProcessInfo.thermalState`.

## 3. Riesgos y limitaciones abiertas

- No compilado ni probado físicamente en iPad Air 2 (entorno Linux sin Xcode).
- Los UUID y comandos de `LEDBLE FFE0/FFE1` deben confirmarse visualmente en el automóvil con el panel de prueba manual (confirmación GATT ≠ color físico emitido).
- iPadOS 15 no expone temperatura exacta en °C ni consumo en Watts por API pública.
- Un único micrófono en cabina no puede aislar instrumentos perfectamente frente a ruido intenso de motor, aire acondicionado o conversación.
