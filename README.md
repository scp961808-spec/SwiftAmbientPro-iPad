# Swift Ambient Pro — iPad Edition (v1.0.0, Build 1)

Aplicación nativa independiente en Swift para controlar las luces ambientales LEDBLE `FFE0/FFE1` (tira RGB analógica de 4 pines) de un Suzuki Swift Boosterjet 2020 desde un **iPad Air 2 Wi-Fi (Apple A8X ARM64, iPadOS 15.8.8)**.

## Bloqueo explícito del entorno de generación

Este código fue generado en un entorno **Debian GNU/Linux 12 (x86_64)** sin macOS, Xcode, SDK de iPadOS ni toolchain de Swift (`swift`/`swiftc`/`xcodebuild`). Por honestidad técnica:

- **No se generó ni falsificó ningún archivo `.ipa` binario ni hash de IPA.**
- **No se ejecutó `swift test` ni compilación ARM64 en este entorno.**
- Las pruebas de referencia lógica y generación del ZIP de diagnóstico sintético se validaron en Python 3.11 en el sandbox; el proyecto SwiftPM y `project.yml` (XcodeGen) están listos para compilar en macOS/Xcode.

## Principios y restricciones cumplidas

- Uso completamente **sin internet** (funciona con Wi-Fi apagado y solo Bluetooth activo).
- **Única fuente de música:** micrófono integrado del iPad (`AVAudioEngine` + `Accelerate/vDSP`). Sin captura interna, sin Spotify, sin YAMNet, sin LiteRT, sin ONNX, sin Silero en v1.0.0.
- **Sin grabación ni transmisión** de audio bruto, PCM, conversaciones, MAC completas ni seriales.
- **Sin OTA ni modificación de firmware** del módulo `LEDBLE` (`ST17H66B`), sin ESP32/Arduino/OBD/CAN.
- **Proyecto independiente:** el proyecto Android `SwiftAmbientPro` no fue modificado.

## Compilación rápida en macOS (Xcode 14+ / 15+)

```bash
brew install xcodegen
cd SwiftAmbientPro-iPad
xcodegen generate
swift test
open SwiftAmbientPro-iPad.xcodeproj
```

Para generar el `.ipa` instalable en el iPad Air 2 (iPadOS 15.8.8), consulta `docs/COMPILACION_E_INSTALACION.md`.
