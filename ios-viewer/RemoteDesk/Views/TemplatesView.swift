import SwiftUI
import UniformTypeIdentifiers

/// Keyboards tab: your overlay templates.
struct TemplatesView: View {
    @EnvironmentObject private var store: TemplateStore
    @State private var importing = false
    @State private var message: String?
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(store.templates) { t in
                        NavigationLink(value: t.id) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.headline)
                                Text(t.buttons.count == 1 ? "1 button" : "\(t.buttons.count) buttons")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button { store.duplicate(t) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            if let url = store.exportURL(for: t) {
                                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                            }
                            Button(role: .destructive) { store.delete(t) } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { store.templates[$0] }.forEach(store.delete)
                    }
                } footer: {
                    Text("Pick an overlay during a session with the grid button in the info bar. Each PC remembers the last one you used. Long-press a template to duplicate or share it.")
                }
            }
            .navigationTitle("Keyboards")
            .navigationDestination(for: UUID.self) { id in
                if let t = store.template(id: id) {
                    TemplateEditorView(template: t)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            let t = OverlayTemplate(name: "New layout")
                            store.save(t)
                            path.append(t.id)
                        } label: { Label("New layout", systemImage: "plus") }
                        Button { importing = true } label: { Label("Import file…", systemImage: "square.and.arrow.down") }
                        Button {
                            OverlayTemplate.starters.forEach { var t = $0; t.id = UUID(); store.save(t) }
                        } label: { Label("Add starter layouts", systemImage: "sparkles") }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                if case let .success(url) = result {
                    message = store.importFile(at: url).map { "Imported \"\($0)\"." } ?? "That file isn't a Remote Desk layout."
                }
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
    }
}
