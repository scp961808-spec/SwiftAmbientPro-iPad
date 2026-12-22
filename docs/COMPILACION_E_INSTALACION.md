# Compilación e instalación (iPad Air 2, iPadOS 15.8.8)

## Requisitos de compilación
Este proyecto requiere **macOS** con **Xcode 14 o superior** (iOS SDK 15+ / ARM64). No es posible compilar SwiftUI + CoreBluetooth + AVAudioEngine nativamente desde Linux ni Windows sin un toolchain de macOS/SDK oficial.

## Pasos para compilar y probar
```bash
# 1. Instalar XcodeGen (si no lo tienes)
brew install xcodegen

# 2. Entrar al proyecto
cd SwiftAmbientPro-iPad

# 3. Ejecutar pruebas unitarias del núcleo portable
swift test

# 4. Generar el proyecto de Xcode
xcodegen generate

# 5. Abrir en Xcode y compilar para ARM64 (iOS 15.0+)
open SwiftAmbientPro-iPad.xcodeproj
```

## Generación de archivo `.ipa` (desde Xcode Archive sin firma de tienda)
```bash
xcodebuild -project SwiftAmbientPro-iPad.xcodeproj \
  -scheme SwiftAmbientPro-iPad \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  CODE_SIGNING_ALLOWED=NO \
  build

mkdir -p Payload
cp -R build/Release-iphoneos/SwiftAmbientPro-iPad.app Payload/
zip -r SwiftAmbientPro-iPad-1.0.0-build1.ipa Payload/
```

## Notas sobre instalación y estado del dispositivo
- **Instalación prevista:** el archivo `.ipa` ARM64 estándar utiliza exclusivamente APIs públicas nativas de iPadOS 15 (`CoreBluetooth`, `AVFoundation`, `Accelerate`, `SwiftUI`). Puedes instalarlo con tu instalador local habitual (por ejemplo, TrollStore en iPadOS 15.8.8 si confirmas que funciona correctamente en tu equipo) o firmándolo desde Xcode con tu Apple ID.
- **Actualización conservando datos:** mantén siempre el mismo identificador `com.swiftambientpro.ipad` para conservar `settings.json` y los historiales NDJSON de `Documents/SwiftAmbientPro/diagnostics/`.
- **Sin dependencias de jailbreak:** v1.0.0 no utiliza tweaks, hooks, daemons ni servicios persistentes; funciona exactamente igual esté activo o no cualquier entorno rootless.
