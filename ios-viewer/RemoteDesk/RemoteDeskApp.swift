import SwiftUI

@main
struct RemoteDeskApp: App {
    @StateObject private var hostStore = HostStore()
    @StateObject private var client = HostClient()
    @StateObject private var lock = AppLock()
    @StateObject private var templates = TemplateStore()
    @StateObject private var tv = TvClient()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(hostStore)
                .environmentObject(client)
                .environmentObject(lock)
                .environmentObject(templates)
                .environmentObject(tv)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var lock: AppLock
    @EnvironmentObject private var client: HostClient
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            TabView {
                HostsView()
                    .tabItem { Label("Hosts", systemImage: "display") }
                TVView()
                    .tabItem { Label("TV", systemImage: "tv") }
                TemplatesView()
                    .tabItem { Label("Keyboards", systemImage: "keyboard") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }

            if lock.isLocked {
                LockScreen { lock.unlock() }
            }
        }
        .onAppear { lock.unlock() }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background:
                lock.lockIfEnabled()
            case .active:
                lock.unlock()
            default:
                break
            }
        }
    }
}

private struct LockScreen: View {
    var unlock: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 56))
            Text("Remote Desk is locked")
                .font(.title2.bold())
            Button("Unlock", action: unlock)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
