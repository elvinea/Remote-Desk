import Foundation

/// Overlay templates, saved as JSON files in the app's Documents/Templates folder
/// (visible in the Files app under "On My iPhone → Remote Desk").
final class TemplateStore: ObservableObject {
    @Published private(set) var templates: [OverlayTemplate] = []

    private let folder: URL
    private let hostDefaultsKey = "templateForHost.v1"
    private let seededKey = "templatesSeeded.v1"
    private let seededTVKey = "templatesSeededTV.v1"

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Templates", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if !UserDefaults.standard.bool(forKey: seededKey) {
            OverlayTemplate.starters.forEach(save)
            UserDefaults.standard.set(true, forKey: seededKey)
            UserDefaults.standard.set(true, forKey: seededTVKey)
        }
        // Added later: give existing installs the TV Remote layout once.
        if !UserDefaults.standard.bool(forKey: seededTVKey) {
            save(OverlayTemplate.tvRemote)
            UserDefaults.standard.set(true, forKey: seededTVKey)
        }
        reload()
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        templates = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(OverlayTemplate.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func template(id: UUID?) -> OverlayTemplate? {
        guard let id else { return nil }
        return templates.first { $0.id == id }
    }

    func save(_ template: OverlayTemplate) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(template) {
            try? data.write(to: fileURL(for: template.id), options: .atomic)
        }
        reload()
    }

    func delete(_ template: OverlayTemplate) {
        try? FileManager.default.removeItem(at: fileURL(for: template.id))
        reload()
    }

    func duplicate(_ template: OverlayTemplate) {
        var copy = template
        copy.id = UUID()
        copy.name = template.name + " copy"
        copy.buttons = template.buttons.map { var b = $0; b.id = UUID(); return b }
        save(copy)
    }

    /// Writes a template to a temporary file for sharing (AirDrop, Files, Messages…).
    func exportURL(for template: OverlayTemplate) -> URL? {
        let safe = template.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).remotedesk.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(template), (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    /// Imports a template file. Returns its name, or nil if the file isn't a template.
    @discardableResult
    func importFile(at url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              var template = try? JSONDecoder().decode(OverlayTemplate.self, from: data) else { return nil }
        if templates.contains(where: { $0.id == template.id }) {
            template.id = UUID() // don't overwrite an existing one
        }
        save(template)
        return template.name
    }

    // MARK: - Per-host default

    func defaultTemplateId(forHost hostId: String) -> UUID? {
        let map = UserDefaults.standard.dictionary(forKey: hostDefaultsKey) as? [String: String] ?? [:]
        return map[hostId].flatMap(UUID.init(uuidString:))
    }

    func setDefault(_ templateId: UUID?, forHost hostId: String) {
        var map = UserDefaults.standard.dictionary(forKey: hostDefaultsKey) as? [String: String] ?? [:]
        map[hostId] = templateId?.uuidString
        UserDefaults.standard.set(map, forKey: hostDefaultsKey)
    }

    private func fileURL(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).json")
    }
}
