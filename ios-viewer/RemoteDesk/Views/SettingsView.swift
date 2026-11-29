import SwiftUI

struct SettingsView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("About") {
                    LabeledContent("Version", value: version)
                    LabeledContent("Build phase", value: "1 – set-up")
                }
                Section("Security") {
                    Toggle("Require Face ID", isOn: .constant(false))
                        .disabled(true)
                    Text("Face ID lock arrives with pairing in Phase 2.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
