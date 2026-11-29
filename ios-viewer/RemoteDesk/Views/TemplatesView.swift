import SwiftUI

struct TemplatesView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "keyboard.badge.ellipsis")
                    .font(.system(size: 56))
                    .foregroundStyle(.secondary)
                Text("Overlay keyboards")
                    .font(.title2.bold())
                Text("Build your own button layouts and save them as templates. Coming in Phase 5.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Keyboards")
        }
    }
}
