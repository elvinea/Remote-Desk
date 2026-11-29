import SwiftUI

/// Edit one overlay layout: drag buttons to move them, drag the corner dot to resize, tap to change what they do.
struct TemplateEditorView: View {
    @EnvironmentObject private var store: TemplateStore
    @State private var template: OverlayTemplate
    @State private var editingId: UUID?
    @State private var renaming = false
    @State private var newName = ""
    @State private var pendingSave: DispatchWorkItem?

    init(template: OverlayTemplate) {
        _template = State(initialValue: template)
    }

    /// The canvas has the phone's landscape shape, so layouts match the session screen.
    private var screenAspect: CGFloat {
        let b = UIScreen.main.bounds
        return max(b.width, b.height) / max(1, min(b.width, b.height))
    }

    var body: some View {
        VStack(spacing: 12) {
            canvas
                .aspectRatio(screenAspect, contentMode: .fit)
                .padding(.horizontal, 8)

            Text("Drag to move · drag the corner dot to resize · tap to edit. Rotate the phone for a bigger canvas.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            List {
                ForEach(template.buttons) { b in
                    Button {
                        editingId = b.id
                    } label: {
                        HStack {
                            RoundedRectangle(cornerRadius: 4).fill(b.color).frame(width: 18, height: 18)
                            VStack(alignment: .leading) {
                                Text(b.label).foregroundStyle(.primary)
                                Text("\(b.summary) · \(b.action.isPad ? "Pad" : b.behaviour.label)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { template.buttons.remove(atOffsets: $0) }
            }
            .listStyle(.plain)
        }
        .navigationTitle(template.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button { add(.keys([0x20]), label: "Key") } label: { Label("Key button", systemImage: "keyboard") }
                    Button { add(.sequence([0x31, 0x32]), label: "Macro") } label: { Label("Key sequence", systemImage: "list.number") }
                    Button { add(.mouse(0), label: "Click") } label: { Label("Mouse button", systemImage: "cursorarrow.click") }
                    Button {
                        add(.dpad(up: 0x57, left: 0x41, down: 0x53, right: 0x44), label: "Move", w: 0.2, h: 0.36)
                    } label: { Label("D-pad (WASD)", systemImage: "dpad") }
                } label: {
                    Image(systemName: "plus")
                }
                Button {
                    newName = template.name
                    renaming = true
                } label: {
                    Image(systemName: "pencil")
                }
                .accessibilityLabel("Rename")
            }
        }
        .alert("Rename layout", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let trimmed = newName.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { template.name = trimmed }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: Binding(
            get: { editingId.map(EditID.init) },
            set: { editingId = $0?.id }
        )) { item in
            if let index = template.buttons.firstIndex(where: { $0.id == item.id }) {
                ButtonEditorView(button: $template.buttons[index]) {
                    template.buttons.remove(at: index)
                    editingId = nil
                }
            }
        }
        .onChange(of: template) { t in
            // Save shortly after edits stop (not on every drag step).
            pendingSave?.cancel()
            let work = DispatchWorkItem { store.save(t) }
            pendingSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        .onDisappear {
            pendingSave?.cancel()
            store.save(template)
        }
    }

    private struct EditID: Identifiable { let id: UUID }

    // MARK: - Canvas

    private var canvas: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.black)
                GridLines()
                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                ForEach($template.buttons) { $b in
                    EditableButton(button: $b, canvas: geo.size) {
                        editingId = b.id
                    }
                }
            }
        }
    }

    private func add(_ action: OverlayButton.Action, label: String, w: Double = 0.1, h: Double = 0.16) {
        let b = OverlayButton(label: label, x: 0.5 - w / 2, y: 0.5 - h / 2, w: w, h: h, action: action,
                              behaviour: action.isPad ? .hold : .tap)
        template.buttons.append(b)
        editingId = b.id
    }
}

private extension OverlayButton.Action {
    var isPad: Bool {
        if case .dpad = self { return true }
        return false
    }
}

/// A button on the editing canvas.
private struct EditableButton: View {
    @Binding var button: OverlayButton
    let canvas: CGSize
    let onTap: () -> Void

    @State private var dragStart: CGPoint?
    @State private var sizeStart: CGSize?

    private let snap = 0.01

    var body: some View {
        let w = button.w * canvas.width
        let h = button.h * canvas.height
        ZStack(alignment: .bottomTrailing) {
            Group {
                if case .dpad = button.action {
                    Circle().fill(button.color.opacity(max(button.opacity, 0.4)))
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(button.color.opacity(max(button.opacity, 0.4)))
                }
            }
            .overlay(
                Text(button.label)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.4)
                    .lineLimit(2)
                    .padding(2)
            )
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { g in
                        let start = dragStart ?? CGPoint(x: button.x, y: button.y)
                        if dragStart == nil { dragStart = start }
                        button.x = snapped(clamp(start.x + g.translation.width / canvas.width, 0, 1 - button.w))
                        button.y = snapped(clamp(start.y + g.translation.height / canvas.height, 0, 1 - button.h))
                    }
                    .onEnded { _ in dragStart = nil }
            )

            // Resize handle
            Circle()
                .fill(Color.white)
                .frame(width: 18, height: 18)
                .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 1))
                .offset(x: 7, y: 7)
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            let start = sizeStart ?? CGSize(width: button.w, height: button.h)
                            if sizeStart == nil { sizeStart = start }
                            button.w = snapped(clamp(start.width + g.translation.width / canvas.width, 0.04, 1 - button.x))
                            button.h = snapped(clamp(start.height + g.translation.height / canvas.height, 0.06, 1 - button.y))
                        }
                        .onEnded { _ in sizeStart = nil }
                )
        }
        .frame(width: w, height: h)
        .offset(x: button.x * canvas.width, y: button.y * canvas.height)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), max(lo, hi)) }
    private func snapped(_ v: Double) -> Double { (v / snap).rounded() * snap }
}

private struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let n = 10
        for i in 1..<n {
            let x = rect.width * CGFloat(i) / CGFloat(n)
            let y = rect.height * CGFloat(i) / CGFloat(n)
            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: rect.height))
            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return p
    }
}

// MARK: - Button settings

struct ButtonEditorView: View {
    @Binding var button: OverlayButton
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Kind: String, CaseIterable, Identifiable {
        case keys = "Keys", sequence = "Sequence", mouse = "Mouse", dpad = "D-pad"
        var id: String { rawValue }
    }

    @State private var picking: PickTarget?

    private enum PickTarget: Identifiable {
        case append
        case pad(Int) // 0 up, 1 left, 2 down, 3 right
        var id: String {
            switch self {
            case .append: return "append"
            case let .pad(i): return "pad\(i)"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            switch button.action {
            case .keys: return .keys
            case .sequence: return .sequence
            case .mouse: return .mouse
            case .dpad: return .dpad
            }
        } set: { new in
            switch new {
            case .keys: button.action = .keys(keyList.isEmpty ? [0x20] : keyList)
            case .sequence: button.action = .sequence(keyList.isEmpty ? [0x31] : keyList)
            case .mouse: button.action = .mouse(0)
            case .dpad:
                button.action = .dpad(up: 0x57, left: 0x41, down: 0x53, right: 0x44)
                button.behaviour = .hold
            }
        }
    }

    private var keyList: [UInt16] {
        switch button.action {
        case let .keys(k), let .sequence(k): return k
        default: return []
        }
    }

    private func setKeys(_ keys: [UInt16]) {
        switch button.action {
        case .keys: button.action = .keys(keys)
        case .sequence: button.action = .sequence(keys)
        default: break
        }
    }

    private var padKeys: [UInt16] {
        if case let .dpad(u, l, d, r) = button.action { return [u, l, d, r] }
        return [0x57, 0x41, 0x53, 0x44]
    }

    private func setPad(_ k: [UInt16]) {
        button.action = .dpad(up: k[0], left: k[1], down: k[2], right: k[3])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Label") {
                    TextField("Label", text: $button.label)
                }

                Section("Type") {
                    Picker("Type", selection: kind) {
                        ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                switch kind.wrappedValue {
                case .keys, .sequence:
                    Section {
                        ForEach(Array(keyList.enumerated()), id: \.offset) { _, vk in
                            Text(KeyCatalog.name(for: vk))
                        }
                        .onDelete { offsets in
                            var k = keyList
                            k.remove(atOffsets: offsets)
                            setKeys(k)
                        }
                        .onMove { from, to in
                            var k = keyList
                            k.move(fromOffsets: from, toOffset: to)
                            setKeys(k)
                        }
                        Button { picking = .append } label: { Label("Add key", systemImage: "plus") }
                    } header: {
                        Text(kind.wrappedValue == .keys ? "Keys pressed together" : "Keys pressed one after another")
                    } footer: {
                        Text(kind.wrappedValue == .keys
                             ? "E.g. Ctrl + C. Put modifiers (Ctrl, Shift, Alt) first."
                             : "A simple macro: each key is tapped in order.")
                    }

                case .mouse:
                    Section("Mouse button") {
                        Picker("Button", selection: Binding(
                            get: { if case let .mouse(b) = button.action { return b } else { return 0 } },
                            set: { button.action = .mouse($0) })) {
                            Text("Left").tag(UInt8(0))
                            Text("Right").tag(UInt8(1))
                            Text("Middle").tag(UInt8(2))
                        }
                        .pickerStyle(.segmented)
                    }

                case .dpad:
                    Section {
                        ForEach(0..<4, id: \.self) { i in
                            Button {
                                picking = .pad(i)
                            } label: {
                                LabeledContent(["Up", "Left", "Down", "Right"][i], value: KeyCatalog.name(for: padKeys[i]))
                            }
                        }
                        HStack {
                            Button("W A S D") { setPad([0x57, 0x41, 0x53, 0x44]) }
                            Spacer()
                            Button("Arrow keys") { setPad([0x26, 0x25, 0x28, 0x27]) }
                        }
                        .buttonStyle(.bordered)
                    } header: {
                        Text("Directions")
                    } footer: {
                        Text("Hold and slide your thumb; diagonals press two keys.")
                    }
                }

                if kind.wrappedValue != .dpad {
                    Section {
                        Picker("Behaviour", selection: $button.behaviour) {
                            ForEach(OverlayButton.Behaviour.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } header: {
                        Text("Behaviour")
                    } footer: {
                        Text("Tap: press and release. Hold: held while your finger is on it. Toggle: tap once to hold, again to release.")
                    }
                }

                Section("Look") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(OverlayPalette.colors, id: \.hex) { c in
                                Circle()
                                    .fill(Color(hex: c.hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(Color.primary, lineWidth: button.colorHex == c.hex ? 3 : 0))
                                    .onTapGesture { button.colorHex = c.hex }
                                    .accessibilityLabel(c.name)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    VStack(alignment: .leading) {
                        Text("Visibility: \(Int(button.opacity * 100))%")
                        Slider(value: $button.opacity, in: 0.1...1)
                    }
                }

                Section {
                    Button("Delete button", role: .destructive) {
                        dismiss()
                        onDelete()
                    }
                }
            }
            .navigationTitle("Button")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if kind.wrappedValue == .keys || kind.wrappedValue == .sequence { EditButton() }
                }
            }
            .sheet(item: $picking) { target in
                KeyPickerView { vk in
                    switch target {
                    case .append:
                        setKeys(keyList + [vk])
                    case let .pad(i):
                        var k = padKeys
                        k[i] = vk
                        setPad(k)
                    }
                }
            }
        }
    }
}

/// Pick one key from the catalog.
struct KeyPickerView: View {
    let onPick: (UInt16) -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 8)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(KeyCatalog.groups) { group in
                        Text(group.name).font(.headline)
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(group.keys) { key in
                                Button {
                                    onPick(key.vk)
                                    dismiss()
                                } label: {
                                    Text(key.name)
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Choose a key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
