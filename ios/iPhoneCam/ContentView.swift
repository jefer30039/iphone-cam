import SwiftUI

struct ContentView: View {
    @State private var controller = StreamController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            if controller.cameraDenied {
                permissionMessage
            } else {
                CameraPreview(camera: controller.camera)
                    .ignoresSafeArea()
            }

            controlPanel
                .padding()
        }
        .onAppear { controller.onAppear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.becameActive() }
        }
        .persistentSystemOverlays(controller.isStreaming ? .hidden : .automatic)
    }

    // MARK: - Piezas

    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(controller.status.text)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }

            VStack(alignment: .leading, spacing: 4) {
                Label(wifiText, systemImage: "wifi")
                Label("USB: ejecuta iphone-cam en la PC", systemImage: "cable.connector")
                if let error = controller.cameraError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Picker("Resolución", selection: Binding(
                get: { controller.resolution },
                set: { controller.setResolution($0) }
            )) {
                ForEach(Resolution.allCases) { resolution in
                    Text(resolution.rawValue).tag(resolution)
                }
            }
            .pickerStyle(.segmented)
            .disabled(controller.isStreaming)

            Button(action: controller.toggleStreaming) {
                Label(controller.isStreaming ? "Detener" : "Transmitir",
                      systemImage: controller.isStreaming ? "stop.fill" : "dot.radiowaves.left.and.right")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.isStreaming ? .red : .accentColor)
            .controlSize(.large)
            .disabled(controller.cameraDenied)
        }
        .padding()
        .frame(maxWidth: 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var permissionMessage: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 44))
            Text("Sin acceso a la cámara")
                .font(.headline)
            Text("Actívalo en Ajustes › iPhone Cam › Cámara.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Abrir Ajustes") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        .foregroundStyle(.white)
        .padding()
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var wifiText: String {
        if let address = controller.wifiAddress {
            return "Wi‑Fi: \(address):\(StreamController.port)"
        }
        return "Wi‑Fi: sin conexión"
    }

    private var statusColor: Color {
        switch controller.status {
        case .idle: return .gray
        case .starting, .waiting: return .yellow
        case .connected: return .green
        case .error: return .red
        }
    }
}

#Preview {
    ContentView()
}
