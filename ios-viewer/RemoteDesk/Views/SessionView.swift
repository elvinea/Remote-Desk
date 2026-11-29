import SwiftUI

/// Connected-to-host screen: the host's live screen, fullscreen.
/// Touches control the PC; the small button in the corner shows or hides the info bar.
struct SessionView: View {
    let host: RemoteHost

    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var client: HostClient
    @EnvironmentObject private var templates: TemplateStore
    @State private var overlayId: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showHUD = true
    @State private var keyboardVisible = false
    @AppStorage("mouseMode") private var mouseModeRaw = MouseMode.trackpad.rawValue

    private var mouseMode: MouseMode { MouseMode(rawValue: mouseModeRaw) ?? .trackpad }

    private var isConnected: Bool {
        if case .connected = client.state { return true }
        return false
    }

    var body: some View {
        Group {
            if isConnected {
                liveView
            } else {
                statusView
            }
        }
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isConnected ? .hidden : .visible, for: .navigationBar, .tabBar)
        .statusBarHidden(isConnected)
        .onAppear {
            overlayId = templates.defaultTemplateId(forHost: host.id)
            client.connect(to: host, store: store)
        }
        .onDisappear { client.disconnect() }
        .onChange(of: client.state) { state in
            if case .connected = state {
                client.startVideo()
                hideHUDSoon()
            }
        }
        .onChange(of: scenePhase) { phase in
            // iOS pauses the stream in the background; restart it cleanly on return.
            if phase == .active, isConnected { client.startVideo() }
        }
    }

    // MARK: - Live screen

    private var liveView: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VideoLayerView(renderer: client.renderer)
                .ignoresSafeArea()

            InputSurface(client: client, mode: mouseMode, videoSize: client.videoSize, keyboardVisible: $keyboardVisible)
                .ignoresSafeArea()

            if let template = templates.template(id: overlayId) {
                OverlayLayer(template: template, client: client)
                    .ignoresSafeArea()
                    .id(template)
            }

            if let error = client.videoError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(error)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                    Button("Retry") { client.startVideo() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else if client.videoSize == nil {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("Starting screen…").foregroundStyle(.white)
                }
                .allowsHitTesting(false)
            }

            if let err = client.notice ?? client.controllerError {
                VStack {
                    Spacer()
                    HStack(alignment: .top) {
                        Image(systemName: client.notice != nil ? "info.circle.fill" : "gamecontroller.fill").foregroundStyle(.orange)
                        Text(err).font(.footnote).foregroundStyle(.white)
                        Button {
                            if client.notice != nil { client.notice = nil } else { client.controllerError = nil }
                        } label: { Image(systemName: "xmark") }
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .environment(\.colorScheme, .dark)
                    .padding()
                }
            }

            if showHUD {
                VStack {
                    hud
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                VStack {
                    HStack {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showHUD = true }
                        } label: {
                            Image(systemName: "chevron.down.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(8)
                        }
                        .accessibilityLabel("Show controls")
                        Spacer()
                    }
                    Spacer()
                }
            }
        }
    }

    private var hud: some View {
        HStack(spacing: 12) {
            Button {
                client.disconnect()
                dismiss()
            } label: {
                Label("Disconnect", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .font(.title2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).font(.headline).lineLimit(1)
                Text(statsLine)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if client.screens.count > 1 {
                Button {
                    client.nextScreen()
                } label: {
                    Label("\(client.currentScreen + 1)/\(client.screens.count)", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline.bold())
                        .accessibilityLabel("Screen \(client.currentScreen + 1) of \(client.screens.count). Tap for next screen.")
                }
                .buttonStyle(.bordered)
            }

            Button {
                mouseModeRaw = (mouseMode == .trackpad ? MouseMode.touch : .trackpad).rawValue
            } label: {
                Image(systemName: mouseMode == .trackpad ? "cursorarrow.rays" : "hand.tap.fill")
                    .font(.title3)
                    .frame(width: 32)
            }
            .accessibilityLabel(mouseMode == .trackpad ? "Trackpad mode (tap to switch to touch)" : "Touch mode (tap to switch to trackpad)")

            Menu {
                Button {
                    selectOverlay(nil)
                } label: {
                    if overlayId == nil { Label("No overlay", systemImage: "checkmark") } else { Text("No overlay") }
                }
                ForEach(templates.templates) { t in
                    Button {
                        selectOverlay(t.id)
                    } label: {
                        if overlayId == t.id { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                    }
                }
            } label: {
                Image(systemName: overlayId == nil ? "square.grid.3x3" : "square.grid.3x3.fill")
                    .font(.title3)
                    .frame(width: 32)
            }
            .accessibilityLabel("Overlay keyboard")

            Button {
                keyboardVisible.toggle()
            } label: {
                Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.title3)
                    .frame(width: 32)
            }
            .accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showHUD = false }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.title3)
                    .frame(width: 28)
            }
            .accessibilityLabel("Hide controls")

            Button {
                client.muted.toggle()
            } label: {
                Image(systemName: client.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.title3)
                    .frame(width: 32)
            }
            .accessibilityLabel(client.muted ? "Unmute" : "Mute")

        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .environment(\.colorScheme, .dark)
    }

    private var statsLine: String {
        var parts: [String] = []
        if let size = client.videoSize { parts.append("\(Int(size.width))×\(Int(size.height))") }
        parts.append("\(client.fps) fps")
        if let ms = client.latencyMs { parts.append("\(ms) ms") }
        if let enc = client.encoder { parts.append(Self.friendlyEncoder(enc)) }
        if client.controllerName != nil { parts.append("🎮") }
        return parts.joined(separator: " · ")
    }

    private static func friendlyEncoder(_ e: String) -> String {
        switch e {
        case "h264_nvenc": return "NVIDIA GPU"
        case "h264_qsv": return "Intel GPU"
        case "h264_amf": return "AMD GPU"
        case "libx264": return "CPU"
        default: return e
        }
    }

    /// Switch overlay; remembered as this host's default.
    private func selectOverlay(_ id: UUID?) {
        overlayId = id
        templates.setDefault(id, forHost: host.id)
    }

    private func hideHUDSoon() {
        showHUD = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            withAnimation(.easeInOut(duration: 0.3)) { showHUD = false }
        }
    }

    // MARK: - Connecting / failed

    private var statusView: some View {
        VStack(spacing: 20) {
            Image(systemName: host.symbolName)
                .font(.system(size: 56))
                .foregroundStyle(.secondary)

            switch client.state {
            case .idle:
                Text("Not connected")
                Button("Connect") { client.connect(to: host, store: store) }
                    .buttonStyle(.borderedProminent)

            case let .connecting(name):
                ProgressView()
                Text("Connecting to \(name)…")

            case .connected:
                EmptyView()

            case let .failed(message):
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Try again") { client.connect(to: host, store: store) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
