import SwiftUI

@main
struct RemoteDeskApp: App {
    @StateObject private var hostStore = HostStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(hostStore)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            HostsView()
                .tabItem { Label("Hosts", systemImage: "display") }
            TemplatesView()
                .tabItem { Label("Keyboards", systemImage: "keyboard") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
