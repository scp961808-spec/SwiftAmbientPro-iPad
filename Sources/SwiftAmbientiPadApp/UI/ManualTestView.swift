#if canImport(SwiftUI)
import SwiftUI
import SwiftAmbientCore

struct ManualTestView: View {
    @EnvironmentObject var controller: AppController
    @State private var testBrightness: Double = 60
    @State private var lastConfirmedLabel: String = "—"

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Panel de prueba manual (solo vehículo detenido)")
                .font(.title2.bold())
            Text("La confirmación BLE GATT o escritura sin respuesta NO prueba el color físico emitido. Pulsa \"Confirmar visualmente\" solo si la tira RGB muestra el color esperado.")
                .font(.subheadline)
                .foregroundColor(.orange)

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
                        .padding(.vertical, 28)
                        .background(Color.gray.opacity(0.3))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
            }

            HStack {
                Button(action: {
                    lastConfirmedLabel = controller.lastRgb.hexString
                    controller.confirmPhysicalOutputManually(label: lastConfirmedLabel)
                }) {
                    Label("Confirmar visualmente color actual (\(controller.lastRgb.hexString))", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Spacer()
                Text("Última confirmación física manual: \(lastConfirmedLabel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
            .background(Color.white.opacity(0.05))
            .cornerRadius(12)

            Spacer()
        }
        .padding(24)
    }

    private func testButton(_ title: String, rgb: Rgb, uiColor: Color) -> some View {
        Button(action: {
            controller.sendManualTest(rgb: rgb, brightness: Int(testBrightness))
        }) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(uiColor.opacity(0.85))
                .foregroundColor(title == "BLANCO" ? .black : .white)
                .cornerRadius(12)
        }
    }
}
#endif
