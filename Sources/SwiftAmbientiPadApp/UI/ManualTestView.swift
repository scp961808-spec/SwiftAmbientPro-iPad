#if canImport(SwiftUI)
import SwiftUI
import SwiftAmbientCore

struct ManualTestView: View {
    @EnvironmentObject var controller: AppController
    @State private var testBrightness: Double = 60
    @State private var lastObservationLabel: String = "Pendiente"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Panel de prueba manual (solo vehículo detenido)")
                .font(.title2.bold())
            Text("La confirmación BLE GATT o escritura sin respuesta NO prueba que el controlador aceptó el comando ni que las luces cambiaron. Registra solo lo que veas físicamente.")
                .font(.subheadline)
                .foregroundColor(.orange)

            sessionSummaryBox

            HStack {
                Text("Brillo de prueba: \(Int(testBrightness))%")
                    .font(.headline.monospacedDigit())
                Slider(value: $testBrightness, in: 10...100, step: 10)
            }
            .padding()
            .background(Color.white.opacity(0.06))
            .cornerRadius(12)

            HStack(spacing: 16) {
                testButton("ROJO", rgb: Rgb(255, 0, 0), uiColor: .red)
                testButton("VERDE", rgb: Rgb(0, 255, 0), uiColor: .green)
                testButton("AZUL", rgb: Rgb(0, 0, 255), uiColor: .blue)
                testButton("BLANCO", rgb: Rgb(255, 255, 255), uiColor: .white)
                Button(action: { controller.setMode(.off) }) {
                    Text("APAGAR")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .background(Color.gray.opacity(0.3))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
            }
            .disabled(controller.bleState != .ready)

            HStack(spacing: 12) {
                Button(action: {
                    lastObservationLabel = "Confirmado: \(controller.lastRgb.hexString)"
                    controller.confirmPhysicalOutputManually(label: controller.lastRgb.hexString)
                }) {
                    Label("Confirmar visualmente (\(controller.lastRgb.hexString))", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button(action: {
                    lastObservationLabel = "No cambió nada (\(controller.lastRgb.hexString))"
                    controller.reportNoPhysicalChangeManually()
                }) {
                    Label("No cambió nada", systemImage: "xmark.octagon.fill")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Spacer()
            }
            .padding()
            .background(Color.white.opacity(0.05))
            .cornerRadius(12)

            Text("Última observación manual: \(lastObservationLabel)")
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer()
        }
        .padding(24)
    }

    private var sessionSummaryBox: some View {
        let tel = controller.telemetrySnapshot
        return VStack(alignment: .leading, spacing: 6) {
            Text("Estado: \(controller.bleState.displayName) • Fase init: \(controller.bleInitPhase.displayName)")
                .font(.subheadline.bold())
            Text("Dispositivo: \(controller.settings.lastPeripheralMaskedId) • Perfil aplicado: \(tel.appliedProfileId) (solicitado: \(tel.requestedProfileId))")
                .font(.caption)
                .foregroundColor(.secondary)
            Text("Motivo: \(tel.profileSelectionReason) • Char TX: \(tel.activeWriteCharUUID) (\(tel.activeWriteMode)) • Char RX: \(tel.activeNotifyCharUUID)")
                .font(.caption)
                .foregroundColor(.secondary)
            Text("Enviadas: \(tel.sent) • Sin resp: \(tel.writesWithoutResponse) • GATT ACK: \(tel.confirmedByGatt) • Resp. controlador: \(tel.controllerResponses) • Confirmadas: \(tel.manualPhysicalConfirmations) • Sin cambio: \(tel.manualNoChangeReports)")
                .font(.caption.monospacedDigit())
                .foregroundColor(.white.opacity(0.85))
            Text("Último TX: \(tel.lastHex) • Último RX: \(controller.lastControllerResponseHex)")
                .font(.caption.monospaced())
                .foregroundColor(.secondary)
            if !tel.profileMismatchReason.isEmpty {
                Text("Incompatibilidad: \(tel.profileMismatchReason)")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .cornerRadius(10)
    }

    private func testButton(_ title: String, rgb: Rgb, uiColor: Color) -> some View {
        Button(action: {
            controller.sendManualTest(rgb: rgb, brightness: Int(testBrightness))
        }) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(uiColor.opacity(0.85))
                .foregroundColor(title == "BLANCO" ? .black : .white)
                .cornerRadius(12)
        }
    }
}
#endif
