import SwiftUI

/// Connected-to-host screen. Phase 2a: connection status and latency.
/// Phase 2b puts the live screen here.
struct SessionView: View {
    let host: RemoteHost

    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var client: HostClient

    var body: some View {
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

            case let .connected(name):
                Label("Connected to \(name)", systemImage: "lock.fill")
                    .font(.title3.bold())
                    .foregroundStyle(.green)
                if let ms = client.latencyMs {
                    Text("Round trip: \(ms) ms")
                        .font(.headline.monospacedDigit())
                }
                Text("Encrypted and verified. The live screen arrives in the next build.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Disconnect", role: .destructive) { client.disconnect() }
                    .buttonStyle(.bordered)

            case let .failed(message):
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Try again") { client.connect(to: host, store: store) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { client.connect(to: host, store: store) }
        .onDisappear { client.disconnect() }
    }
}
