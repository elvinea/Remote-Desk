import SwiftUI

struct SettingsView: View {
    @AppStorage(AppLock.settingKey) private var requireFaceID = false
    @EnvironmentObject private var store: HostStore

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Require Face ID", isOn: $requireFaceID)
                } header: {
                    Text("Security")
                } footer: {
                    Text("Asks for Face ID (or your passcode) whenever you open Remote Desk.")
                }

                Section("Paired hosts") {
                    if store.hosts.isEmpty {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                    ForEach(store.hosts) { host in
                        LabeledContent(host.name, value: host.kindLabel)
                    }
                    .onDelete { store.remove(at: $0) }
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    LabeledContent("Build phase", value: "6 – controllers")
                }
            }
            .navigationTitle("Settings")
        }
    }
}
