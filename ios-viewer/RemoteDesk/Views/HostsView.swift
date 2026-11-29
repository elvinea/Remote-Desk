import SwiftUI

struct HostsView: View {
    @EnvironmentObject private var store: HostStore

    var body: some View {
        NavigationStack {
            Group {
                if store.hosts.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(store.hosts) { host in
                            HStack(spacing: 12) {
                                Image(systemName: host.symbolName)
                                    .font(.title2)
                                    .frame(width: 32)
                                VStack(alignment: .leading) {
                                    Text(host.name).font(.headline)
                                    Text(host.kind == .windows ? "Windows PC" : "Android box")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { store.remove(at: $0) }
                    }
                }
            }
            .navigationTitle("Hosts")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        // Phase 2: open the QR scanner to pair a host.
                    } label: {
                        Label("Pair host", systemImage: "qrcode.viewfinder")
                    }
                    .disabled(true)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "display.2")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("No hosts yet")
                .font(.title2.bold())
            Text("Pairing with your PC and Android box arrives in the next build.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
