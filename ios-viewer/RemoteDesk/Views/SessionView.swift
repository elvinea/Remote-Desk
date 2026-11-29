import SwiftUI

/// Connected-to-host screen: the host's live screen, fullscreen.
/// Tap anywhere to show or hide the info bar.
struct SessionView: View {
    let host: RemoteHost

    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var client: HostClient
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showHUD = true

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
        .onAppear { client.connect(to: host, store: store) }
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
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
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

            if showHUD {
                VStack {
                    hud
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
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
                Text(host.name).font(.headline)
                Text(statsLine)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if client.screens.count > 1 {
                Button {
                    client.nextScreen()
                } label: {
                    Label("Screen \(client.currentScreen + 1) of \(client.screens.count)",
                          systemImage: "rectangle.on.rectangle")
                        .font(.subheadline.bold())
                }
                .buttonStyle(.bordered)
            }

            Button {
                client.muted.toggle()
            } label: {
                Image(systemName: client.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.title3)
                    .frame(width: 32)
            }
            .accessibilityLabel(client.muted ? "Unmute" : "Mute")

            Image(systemName: "lock.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Encrypted")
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
