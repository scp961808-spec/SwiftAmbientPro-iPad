# Licencias y referencias técnicas

## Código propio
- `SwiftAmbientPro-iPad` (v1.0.0): código independiente portado a partir de `SwiftAmbientPro-2.5.3-Source.zip` (SHA-256 verificado: `7647d71ec09adfe6e92e4aa988882930d3eda4319a212efaafb4716bc1c24b57`).

## Referencias de protocolo y arquitectura
| Componente / Referencia | Uso en este proyecto | Licencia / Nota |
|---|---|---|
| `chameleonbr/LED_UNION` (`docs/protocol/ledble.md`) | Estructura de tramas `7E FF ... EF`, `7B ... BF` y handshake `2A 02` (datos de interoperabilidad) | MIT License (referenciada en `ProtocolRegistry.kt` de Android 2.5.3) |
| Frameworks nativos Apple (`Foundation`, `CoreBluetooth`, `AVFoundation`, `Accelerate`, `SwiftUI`, `UIKit`) | Transporte BLE, captura de micrófono, FFT/DSP y UI | SDK del sistema iPadOS 15+ (sin dependencias de terceros) |
| `PureSwiftZipWriter` (integrado en `DiagnosticExporter.swift`) | Empaquetado ZIP método 0 (almacenado + CRC-32) sin librerías externas | Implementación propia sin dependencias |

No se incluyen modelos de IA, librerías de terceros ni binarios de firmware en este proyecto.
