# Guía de pruebas físicas — iPad Air 2 + Suzuki Swift Boosterjet 2020

> **Seguridad:** realiza todas las pruebas y revisiones de configuración con el **vehículo completamente detenido** y en un lugar seguro.

## 1. Preparación
1. Desactiva el Wi-Fi del iPad Air 2 y deja **Bluetooth activado** para verificar independencia total de internet.
2. Verifica en Ajustes de iPadOS que la app tenga permisos de **Bluetooth** y **Micrófono**.
3. Enciende el contacto/accesorios del Swift para energizar el módulo `LEDBLE FFE0/FFE1`.

## 2. Verificación BLE y color real (pestaña "Prueba manual")
1. Pulsa **Conectar** y espera el estado `BLE: Listo`.
2. Prueba en orden: **ROJO**, **VERDE**, **AZUL**, **BLANCO** al 60 % y luego **APAGAR**.
3. Confirma visualmente en las tiras RGB del auto si el color coincide (el indicador de la app no prueba la salida física).
4. Si los canales salen intercambiados (por ejemplo, rojo sale verde), regístralo en tus notas para ajustar el mapeo de perfil sin tocar el firmware.
5. Apaga manualmente, reconecta y verifica que no haya destellos indeseados.

## 3. Verificación de efectos y modo nocturno
1. Selecciona **Aurora boreal**, **Océano profundo** y **Nocturno**.
2. Activa **Modo nocturno antideslumbramiento** y comprueba que el brillo queda moderado y sin parpadeos.
3. Cambia el ciclo de efecto (por ejemplo, 10 s y 180 s) y confirma transiciones suaves.

## 4. Verificación musical por micrófono
1. Reproduce música en el estéreo del auto a volumen moderado (motor apagado primero).
2. Cambia a modo **Música** y confirma `Micrófono: Activo`.
3. Observa el cambio de color en golpes de bajo (rojo `255,24,24` / naranja `255,110,0`) y pausas (reposo rojo tenue).
4. Repite con el motor encendido (y luego con aire acondicionado) para calibrar **Ganancia** y **Umbral ruido cabina**.

## 5. Exportación de diagnóstico
1. En **Ajustes y diagnóstico**, pulsa **Exportar ZIP de diagnóstico**.
2. Verifica que la interfaz no se congele.
3. Pulsa **Compartir último ZIP** y guárdalo en Archivos o envíalo por AirDrop para analizarlo con `docs/GUIA_ANALISIS_DIAGNOSTICOS.md`.
