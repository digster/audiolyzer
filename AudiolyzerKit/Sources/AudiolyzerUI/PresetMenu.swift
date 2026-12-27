import EQCore
import SwiftUI
import UniformTypeIdentifiers

/// Chooses and manages presets for the current device.
struct PresetMenu: View {
    @Bindable var model: EqualizerModel
    @State private var isNaming: Naming?
    @State private var name = ""
    @State private var isRemoving = false
    @State private var isImporting = false
    @State private var isExporting = false

    private enum Naming { case new, rename }

    var body: some View {
        Menu {
            Picker("Preset", selection: Binding(get: { model.profile.presetID }, set: { model.select($0) })) {
                Text("Flat").tag(UUID?.none)
                ForEach(model.library.presets) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Save") { model.savePreset() }
                .keyboardShortcut("s")
                .disabled(model.preset == nil || !model.hasUnsavedChanges)
            Button("Save As…") { begin(.new, name: model.preset.map { "\($0.name) Copy" } ?? "My Preset") }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Undo Changes") { model.revert() }.disabled(!model.hasUnsavedChanges)
            Divider()
            Button("Rename…") { begin(.rename, name: model.preset?.name ?? "") }.disabled(model.preset == nil)
            Button("Remove…", role: .destructive) { isRemoving = true }.disabled(model.preset == nil)
            Divider()
            Button { isImporting = true } label: {
                Text("Import AutoEq File…")
                Text(PresetText.downloadHint) // menus show a second line as a subtitle
            }
            .keyboardShortcut("o")
            Button("Export…") { isExporting = true }.keyboardShortcut("e")
        } label: {
            Text(title)
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityLabel("Preset")
        .accessibilityValue(title)
        .help(model.preset?.source.map { "From \($0)" } ?? "Choose how this output sounds")
        .alert(isNaming == .rename ? "Rename Preset" : "Save as New Preset", isPresented: isPresentingName) {
            TextField("Name", text: $name)
            Button(isNaming == .rename ? "Rename" : "Save", action: finishNaming)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove “\(model.preset?.name ?? "")”?", isPresented: $isRemoving) {
            Button("Remove", role: .destructive) { if let preset = model.preset { model.removePreset(preset.id) } }
        } message: {
            Text("Outputs that use it go back to flat. You can’t undo this.")
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.plainText], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { model.importPresets(from: urls) }
        }
        .fileExporter(
            isPresented: $isExporting, document: PresetDocument(text: PresetText.format(model.settings)),
            contentType: .plainText, defaultFilename: "\(model.preset?.name ?? "Audiolyzer") ParametricEQ"
        ) {
            if case .failure(let error) = $0 { model.notice = "The preset couldn’t be exported. \(error.localizedDescription)" }
        }
    }

    private var title: String {
        var name = model.preset?.name ?? "Flat"
        if name.count > 32 { name = name.prefix(31) + "…" }
        return model.hasUnsavedChanges ? "\(name) (edited)" : name
    }

    private var isPresentingName: Binding<Bool> {
        Binding(get: { isNaming != nil }, set: { if !$0 { isNaming = nil } })
    }
    private func begin(_ naming: Naming, name: String) {
        self.name = name
        isNaming = naming
    }
    private func finishNaming() {
        switch isNaming {
        case .new: model.savePreset(as: name)
        case .rename: if let preset = model.preset { model.renamePreset(preset.id, to: name) }
        case nil: break
        }
    }
}

/// A preset as a text file.
private nonisolated struct PresetDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
