import SwiftUI

struct HostsView: View {
    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var client: HostClient
    @State private var showingPair = false

    var body: some View {
        NavigationStack {
            Group {
                if store.hosts.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(store.hosts) { host in
                            NavigationLink(value: host) {
                                HStack(spacing: 12) {
                                    Image(systemName: host.symbolName)
                                        .font(.title2)
                                        .frame(width: 32)
                                    VStack(alignment: .leading) {
                                        Text(host.name).font(.headline)
                                        Text(host.kindLabel)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { store.remove(at: $0) }
                    }
                }
            }
            .navigationTitle("Hosts")
            .navigationDestination(for: RemoteHost.self) { host in
                SessionView(host: host)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingPair = true
                    } label: {
                        Label("Pair host", systemImage: "qrcode.viewfinder")
                    }
                }
            }
            .sheet(isPresented: $showingPair) {
                PairView()
                    .environmentObject(store)
                    .environmentObject(client)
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
            Text("On your PC, right-click the Remote Desk tray icon and choose \"Pair new device…\". Then tap below and scan the code.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Button {
                showingPair = true
            } label: {
                Label("Scan pairing code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
