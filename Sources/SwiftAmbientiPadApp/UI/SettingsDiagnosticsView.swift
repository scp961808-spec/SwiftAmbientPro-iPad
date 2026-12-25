#if canImport(SwiftUI)
import SwiftUI
import UIKit
import SwiftAmbientCore

struct SettingsDiagnosticsView: View {
    @EnvironmentObject var controller: AppController
    @State private var showClearConfirm = false
    @State private var showShareSheet = false

    var body: some View {
        Form {
            Section(header: Text("Dispositivo y protocolo BLE (sin barrido automático)")) {
                HStack {
                    Text("Controlador guardado")
                    Spacer()
                    Text(controller.settings.selectedPeripheralName.isEmpty ? controller.settings.lastPeripheralMaskedId : "\(controller.settings.selectedPeripheralName) (\(controller.settings.lastPeripheralMaskedId))")
                        .foregroundColor(.secondary)
                }

                if !controller.settings.selectedPeripheralId.isEmpty {
                    Button("Olvidar controlador guardado") {
                        controller.forgetSelectedDevice()
                    }
                    .foregroundColor(.orange)
                }

                Picker("Perfil de protocolo preferido", selection: Binding(
                    get: { controller.settings.preferredProfileId },
                    set: { controller.selectPreferredProfile($0) }
                )) {
                    ForEach(ProtocolRegistry.profiles, id: \.id) { profile in
                        let compatible = controller.compatibleProfileIds.isEmpty || controller.compatibleProfileIds.contains(profile.id)
                        Text(compatible ? profile.displayName : "\(profile.displayName) [no compatible]")
                            .tag(profile.id)
                    }
                }

                if let selection = controller.profileSelection {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Aplicado: \(selection.profileId) (\(selection.appliedReason))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let mismatch = selection.mismatchReason, !mismatch.isEmpty {
                            Text(mismatch)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                }

                if !controller.discoveredDevices.isEmpty {
                    ForEach(controller.discoveredDevices) { device in
                        Button(action: { controller.selectDiscoveredDevice(device) }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.subheadline.bold())
                                    Text("\(device.maskedId) • \(device.rssi) dBm • \(device.advertisedServices.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(device.isLikelyLed ? "Candidato LED" : "BLE")
                                    .font(.caption)
                                    .foregroundColor(device.isLikelyLed ? .green : .secondary)
                            }
                        }
                    }
                } else {
                    Text("Pulsa Conectar para escanear dispositivos BLE compatibles (FFE0/FFF0).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: Text("Ambiente y seguridad")) {
                Toggle("Modo nocturno antideslumbramiento", isOn: Binding(
                    get: { controller.settings.nightModeEnabled },
                    set: { controller.toggleNightMode($0) }
                ))
                VStack(alignment: .leading) {
                    Text("Ciclo de efecto: \(Int(controller.settings.effectCycleSeconds)) s (5 s – 60 min)")
                    Slider(
                        value: Binding(
                            get: { controller.settings.effectCycleSeconds },
                            set: { controller.updateCycleSeconds($0) }
                        ),
                        in: 5...3600,
                        step: 5
                    )
                }
            }

            Section(header: Text("Micrófono (DSP exclusivo, sin grabación)")) {
                HStack {
                    Text("Estado de captura")
                    Spacer()
                    Text(controller.micDetail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                VStack(alignment: .leading) {
                    Text(String(format: "Ganancia de entrada: %.2fx", controller.settings.micInputGain))
                    Slider(
                        value: Binding(
                            get: { controller.settings.micInputGain },
                            set: { controller.updateMicCalibration(gain: $0, gate: controller.settings.micNoiseGateMultiplier) }
                        ),
                        in: 0.25...4.0,
                        step: 0.05
                    )
                }
                VStack(alignment: .leading) {
                    Text(String(format: "Umbral ruido cabina: %.2fx", controller.settings.micNoiseGateMultiplier))
                    Slider(
                        value: Binding(
                            get: { controller.settings.micNoiseGateMultiplier },
                            set: { controller.updateMicCalibration(gain: controller.settings.micInputGain, gate: $0) }
                        ),
                        in: 1.0...4.0,
                        step: 0.05
                    )
                }
            }

            Section(header: Text("Swift Diagnostic Center (local, sin internet)")) {
                HStack {
                    Text("Estado térmico reportado")
                    Spacer()
                    Text(controller.thermalLabel).foregroundColor(.secondary)
                }
                Toggle("Diagnóstico avanzado (caduca en 30 min)", isOn: Binding(
                    get: { controller.settings.advancedDiagnosticsEnabled },
                    set: { controller.toggleAdvancedDiagnostics($0) }
                ))
                Button(action: { controller.exportDiagnostics(onlyLastSession: false) }) {
                    Label(controller.isExporting ? "Exportando..." : "Exportar ZIP de diagnóstico", systemImage: "square.and.arrow.up")
                }
                .disabled(controller.isExporting)

                if let url = controller.exportedZipURL {
                    Button("Compartir último ZIP (\(url.lastPathComponent))") {
                        showShareSheet = true
                    }
                }
                if !controller.exportStatusMessage.isEmpty {
                    Text(controller.exportStatusMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Text("Borrar registros manualmente")
                }
            }
        }
        .alert("¿Borrar todos los registros?", isPresented: $showClearConfirm) {
            Button("Cancelar", role: .cancel) {}
            Button("Borrar", role: .destructive) { controller.clearDiagnostics() }
        } message: {
            Text("Esta acción elimina los archivos NDJSON locales de diagnóstico.")
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = controller.exportedZipURL {
                ShareSheet(items: [url])
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
