import SwiftUI

/// Sheet: scan the host's QR code, pair, show the result.
struct PairView: View {
    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var client: HostClient
    @Environment(\.dismiss) private var dismiss

    private enum Step {
        case scanning
        case pairing(String)
        case done(String)
        case failed(String)
    }

    @State private var step: Step = .scanning
    @State private var scanID = UUID()

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Pair a host")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .scanning:
            VStack(spacing: 0) {
                QRScannerView { code in handle(code) }
                    .id(scanID)
                    .ignoresSafeArea(edges: .bottom)
                Text("On your PC: right-click the Remote Desk tray icon → Pair new device…, then point the camera at the QR code.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding()
            }

        case let .pairing(name):
            VStack(spacing: 16) {
                ProgressView()
                Text("Pairing with \(name)…")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .done(name):
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.green)
                Text("Paired with \(name)").font(.title2.bold())
                Text("It's now in your Hosts list. Tap it any time to connect.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case let .failed(message):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.orange)
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Scan again") {
                    scanID = UUID()
                    step = .scanning
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handle(_ code: String) {
        guard let payload = PairingPayload(string: code) else {
            step = .failed("That QR code isn't a Remote Desk pairing code.")
            return
        }
        step = .pairing(payload.hostName)
        client.pair(payload, store: store) { result in
            switch result {
            case let .success(host):
                // Pairing leaves us connected; drop it until the user taps the host.
                client.disconnect()
                step = .done(host.name)
            case let .failure(error):
                step = .failed(error.message)
            }
        }
    }
}
