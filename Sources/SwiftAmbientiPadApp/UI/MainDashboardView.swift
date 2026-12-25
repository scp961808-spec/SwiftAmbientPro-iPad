#if canImport(SwiftUI)
import SwiftUI
import SwiftAmbientCore

struct MainDashboardView: View {
    @EnvironmentObject var controller: AppController
    @State private var selectedTab = 0

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                headerBar
                TabView(selection: $selectedTab) {
                    controlHomeView
                        .tabItem { Label("Control", systemImage: "lightbulb.fill") }
                        .tag(0)
                    ManualTestView()
                        .tabItem { Label("Prueba manual", systemImage: "wrench.and.screwdriver.fill") }
                        .tag(1)
                    SettingsDiagnosticsView()
                        .tabItem { Label("Ajustes y diagnóstico", systemImage: "gearshape.fill") }
                        .tag(2)
                }
            }
            .background(Color(red: 0.06, green: 0.07, blue: 0.09).ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Swift Ambient Pro — iPad v\(AppController.appVersion)")
                    .font(.title3.bold())
                    .foregroundColor(.white)
                Text("Configurar únicamente con el vehículo detenido • Sin internet")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            Spacer()
            statusPill(title: "BLE", value: controller.bleState.displayName, color: blePillColor)
            statusPill(title: "Micrófono", value: controller.micStatus.rawValue, color: micPillColor)
            if controller.bleState != .disconnected {
                Button("Desconectar") { controller.disconnect() }
                    .buttonStyle(.bordered)
            } else {
                Button("Conectar") { controller.connect() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(red: 0.10, green: 0.11, blue: 0.14))
    }

    private var blePillColor: Color {
        switch controller.bleState {
        case .ready: return .green
        case .scanning, .connecting, .discovering, .initializing: return .yellow
        case .degraded: return .red
        case .disconnected, .suspended: return .gray
        }
    }

    private var micPillColor: Color {
        switch controller.micStatus {
        case .running: return .green
        case .requestingPermission, .starting, .noSamples: return .yellow
        case .denied, .failed, .interrupted: return .red
        case .stopped: return .gray
        }
    }

    private func statusPill(title: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
            Text("\(title): \(value)")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.08))
        .cornerRadius(8)
    }

    private var controlHomeView: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 18) {
                if let mismatch = controller.profileSelection?.mismatchReason, !mismatch.isEmpty {
                    Text("Aviso de protocolo: \(mismatch)")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.14))
                        .cornerRadius(8)
                }

                HStack(spacing: 12) {
                    modeButton("Apagado", mode: .off, color: .red)
                    modeButton("Fijo", mode: .solid, color: .orange)
                    modeButton("Efecto", mode: .effect, color: .cyan)
                    modeButton("Música", mode: .music, color: .green)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Brillo global")
                            .font(.headline)
                        Spacer()
                        Text("\(controller.settings.brightnessPercent)%")
                            .font(.headline.monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { Double(controller.settings.brightnessPercent) },
                            set: { controller.updateBrightness(Int($0.rounded())) }
                        ),
                        in: 5...100,
                        step: 5
                    )
                }
                .padding()
                .background(Color.white.opacity(0.06))
                .cornerRadius(12)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Colores favoritos")
                        .font(.headline)
                    HStack(spacing: 12) {
                        ForEach(controller.settings.favorites, id: \.self) { fav in
                            Button(action: { controller.updateSolidColor(fav); controller.setMode(.solid) }) {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(red: Double(fav.r) / 255, green: Double(fav.g) / 255, blue: Double(fav.b) / 255))
                                    .frame(height: 54)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.35), lineWidth: 1))
                            }
                        }
                    }
                }
                .padding()
                .background(Color.white.opacity(0.06))
                .cornerRadius(12)

                if controller.settings.mode == .music {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Detector musical (micrófono)")
                                .font(.headline)
                            Text("Slot actual: \(controller.musicSlotLabel) • \(controller.musicBpmText)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Text(controller.micDetail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(
                                red: Double(controller.lastRgb.r) / 255,
                                green: Double(controller.lastRgb.g) / 255,
                                blue: Double(controller.lastRgb.b) / 255
                            ))
                            .frame(width: 70, height: 42)
                    }
                    .padding()
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(12)
                }

                Spacer()
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 12) {
                Text("Efectos ambientales (\(AmbientCatalog.effects.count))")
                    .font(.headline)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(AmbientCatalog.effects) { effect in
                            let selected = controller.settings.selectedEffectId == effect.id && controller.settings.mode == .effect
                            Button(action: { controller.selectEffect(effect) }) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(effect.name)
                                        .font(.subheadline.bold())
                                        .foregroundColor(.white)
                                    Text("\(effect.category) • \(Int(effect.defaultCycleSeconds)) s")
                                        .font(.caption2)
                                        .foregroundColor(.white.opacity(0.75))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(selected ? Color.blue.opacity(0.45) : Color.white.opacity(0.07))
                                .cornerRadius(10)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
    }

    private func modeButton(_ title: String, mode: AppMode, color: Color) -> some View {
        let active = controller.settings.mode == mode
        return Button(action: { controller.setMode(mode) }) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(active ? color.opacity(0.85) : Color.white.opacity(0.08))
                .foregroundColor(.white)
                .cornerRadius(12)
        }
    }
}
#endif
