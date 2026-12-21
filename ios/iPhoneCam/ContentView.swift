import SwiftUI

struct ContentView: View {
    @State private var controller = StreamController()
    @State private var showsControls = true
    @State private var zoomAtPinchStart: Double?
    @State private var focusPoint: CGPoint?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack(alignment: isLandscape ? .bottomTrailing : .bottom) {
            Color.black.ignoresSafeArea()

            if controller.cameraDenied {
                permissionMessage
            } else {
                preview
            }

            controlPanel
                .padding(isLandscape ? 8 : 16)
        }
        .onAppear { controller.onAppear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.becameActive() }
        }
        .persistentSystemOverlays(controller.isStreaming ? .hidden : .automatic)
    }

    // MARK: - Vista previa

    private var preview: some View {
        CameraPreview(camera: controller.camera)
            .overlay { focusIndicator }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                controller.focus(atPreviewPoint: value.location)
                focusPoint = value.location
            })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = zoomAtPinchStart ?? controller.settings.zoom
                    zoomAtPinchStart = start
                    controller.update { $0.zoom = start * value.magnification }
                }
                .onEnded { _ in zoomAtPinchStart = nil })
            .ignoresSafeArea()
    }

    @ViewBuilder private var focusIndicator: some View {
        if let focusPoint {
            RoundedRectangle(cornerRadius: 4)
                .stroke(.yellow, lineWidth: 1.5)
                .frame(width: 70, height: 70)
                .position(focusPoint)
                .allowsHitTesting(false)
                .task(id: focusPoint) {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { self.focusPoint = nil }
                }
        }
    }

    // MARK: - Panel

    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if showsControls {
                ViewThatFits(in: .vertical) {
                    controls
                    ScrollView { controls }
                }
            }
            streamButton
        }
        .padding(isLandscape ? 12 : 16)
        .frame(maxWidth: isLandscape ? 320 : 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
            Text(controller.status.text)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Spacer()
            Button {
                withAnimation { showsControls.toggle() }
            } label: {
                Image(systemName: showsControls ? "chevron.down" : "slider.horizontal.3")
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(showsControls ? "Ocultar controles" : "Mostrar controles")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(wifiText, systemImage: "wifi")
                Label("PC: abre iPhone Cam o ejecuta iphone-cam", systemImage: "desktopcomputer")
                if controller.isReducedByHeat {
                    Label("El iPhone está caliente: transmitiendo a 720p", systemImage: "thermometer.high")
                        .foregroundStyle(.orange)
                }
                if let error = controller.cameraError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if controller.capabilities.lenses.count > 1 {
                Picker("Lente", selection: binding(\.lens)) {
                    ForEach(controller.capabilities.lenses) { lens in
                        Text(lens.label).tag(lens)
                    }
                }
                .pickerStyle(.segmented)
            }

            Picker("Resolución", selection: Binding(
                get: { controller.resolution },
                set: { controller.setResolution($0) }
            )) {
                ForEach(Resolution.allCases) { resolution in
                    Text(resolution.rawValue).tag(resolution)
                }
            }
            .pickerStyle(.segmented)

            if controller.capabilities.maxZoom > 1 {
                sliderRow("Zoom", systemImage: "plus.magnifyingglass",
                          value: binding(\.zoom), range: 1...controller.capabilities.maxZoom,
                          text: String(format: "%.1f×", controller.settings.zoom))
            }
            if controller.capabilities.exposureRange.lowerBound < controller.capabilities.exposureRange.upperBound {
                sliderRow("Exposición", systemImage: "sun.max",
                          value: binding(\.exposure), range: controller.capabilities.exposureRange,
                          text: String(format: "%+.1f", controller.settings.exposure))
                    .disabled(controller.settings.locked)
            }

            HStack {
                Toggle(isOn: binding(\.locked)) {
                    Label("Bloquear enfoque", systemImage: controller.settings.locked ? "lock.fill" : "lock.open")
                }
                if controller.capabilities.hasTorch {
                    Toggle(isOn: binding(\.torch)) {
                        Label("Linterna", systemImage: "flashlight.on.fill")
                    }
                }
            }
            .toggleStyle(.button)
            .font(.caption)
        }
    }

    private var streamButton: some View {
        Button(action: controller.toggleStreaming) {
            Label(controller.isStreaming ? "Detener" : "Transmitir",
                  systemImage: controller.isStreaming ? "stop.fill" : "dot.radiowaves.left.and.right")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, isLandscape ? 0 : 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(controller.isStreaming ? .red : .accentColor)
        .controlSize(.large)
        .disabled(controller.cameraDenied)
    }

    private func sliderRow(_ title: String, systemImage: String, value: Binding<Double>,
                           range: ClosedRange<Double>, text: String) -> some View {
        HStack {
            Image(systemName: systemImage)
                .frame(width: 22)
            Slider(value: value, in: range) { Text(title) }
            Text(text)
                .font(.caption.monospacedDigit())
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<CameraSettings, Value>) -> Binding<Value> {
        Binding(
            get: { controller.settings[keyPath: keyPath] },
            set: { newValue in controller.update { $0[keyPath: keyPath] = newValue } }
        )
    }

    private var permissionMessage: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 44))
            Text("Sin acceso a la cámara")
                .font(.headline)
            Text("Actívalo en Ajustes › iPhone Cam (o LiveContainer) › Cámara.")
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
