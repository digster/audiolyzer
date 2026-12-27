import AppKit
import AudioEngine
import ServiceManagement
import SwiftUI

public struct SettingsView: View {
    let model: EqualizerModel
    let icons: AppIconSettings

    public init(model: EqualizerModel, icons: AppIconSettings) {
        self.model = model
        self.icons = icons
    }

    public var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings(icons: icons) }
            Tab("Audio", systemImage: "waveform") { AudioSettings(model: model) }
            Tab("Apps", systemImage: "app.badge.checkmark") { AppsSettings(model: model) }
        }
        .frame(width: 480)
    }
}

struct GeneralSettings: View {
    let icons: AppIconSettings
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Show Dock icon", isOn: Binding(get: { icons.showsDockIcon }, set: icons.setDockIcon))
                    .disabled(icons.showsDockIcon && !icons.canHideDockIcon)
                Toggle("Show menu bar icon", isOn: Binding(get: { icons.showsMenuBarIcon }, set: icons.setMenuBarIcon))
                    .disabled(icons.showsMenuBarIcon && !icons.canHideMenuBarIcon)
            } footer: {
                Text(footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
            } footer: {
                if let loginProblem { Text(loginProblem).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // It can also be changed in System Settings.
        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private var footnote: String {
        if !icons.showsDockIcon {
            "The menu bar icon stays on while the Dock icon is hidden, so you can always reach Audiolyzer. It also doesn’t appear when you press Command-Tab."
        } else if !icons.showsMenuBarIcon {
            "The Dock icon stays on while the menu bar icon is hidden, so you can always reach Audiolyzer."
        } else {
            "You can hide one of these, but not both."
        }
    }

    /// macOS keeps this setting, so it is read back instead of being stored twice.
    private func setOpensAtLogin(_ enabled: Bool) {
        loginProblem = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginProblem = "This couldn’t be changed. \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            loginProblem = "Allow Audiolyzer in System Settings > General > Login Items."
        }
    }
}

struct AudioSettings: View {
    @Bindable var model: EqualizerModel

    var body: some View {
        Form {
            Section {
                Picker("Apply the equalizer to", selection: $model.options.scope) {
                    Text("Sound for the current output").tag(TapScope.currentDevice)
                    Text("Sound from every app").tag(TapScope.allApps)
                }
            } footer: {
                Text(
                    model.options.scope == .currentDevice
                        ? "Apps you’ve set to play somewhere else are left alone."
                        : "Apps you’ve set to play somewhere else will move to the current output."
                ).foregroundStyle(.secondary)
            }
            Section {
                Picker("Buffer size", selection: $model.options.bufferFrames) {
                    ForEach(CaptureOptions.bufferSizes, id: \.self) { Text("\($0.formatted()) samples").tag($0) }
                }
            } footer: {
                Text("Smaller means less delay but more work for your Mac. Go larger if you hear crackling.")
                    .foregroundStyle(.secondary)
            }
            Section("Right now") {
                let isPlaying = model.state == .playing
                LabeledContent("Added delay", value: isPlaying ? delay : "Not playing")
                LabeledContent("Sample rate", value: model.device.map { "\($0.sampleRate.formatted()) Hz" } ?? "None")
                LabeledContent("Interruptions", value: isPlaying ? interruptions : "Not playing")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var delay: String {
        (model.measurements.addedDelay * 1_000).formatted(.number.precision(.fractionLength(0))) + " ms"
    }
    /// Taking over the sound always costs one short skip, which isn't a problem.
    private var interruptions: String {
        let count = max(model.measurements.skips - 1, 0) + model.measurements.lateCallbacks
        return count == 0 ? "None" : count.formatted()
    }
}

struct AppsSettings: View {
    @Bindable var model: EqualizerModel
    @State private var isChoosing = false

    var body: some View {
        Form {
            Section {
                if model.options.excludedApps.isEmpty {
                    Text("Every app uses the equalizer.").foregroundStyle(.secondary)
                }
                ForEach(model.options.excludedApps.sorted(), id: \.self) { bundleID in
                    let app = InstalledApp(bundleID: bundleID)
                    HStack {
                        Image(nsImage: app.icon).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                        Text(app.name)
                        Spacer()
                        Button("Remove \(app.name)", systemImage: "minus.circle") {
                            model.options.excludedApps.remove(bundleID)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Apps that play without the equalizer")
            } footer: {
                HStack {
                    Text("Useful for music production and call apps.").foregroundStyle(.secondary)
                    Spacer()
                    Menu("Add App") {
                        ForEach(runningApps, id: \.bundleID) { app in
                            Button(app.name) { model.options.excludedApps.insert(app.bundleID) }
                        }
                        Divider()
                        Button("Choose…") { isChoosing = true }
                    }
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.application]) { result in
            guard case .success(let url) = result else { return }
            if let bundleID = Bundle(url: url)?.bundleIdentifier {
                model.options.excludedApps.insert(bundleID)
            } else {
                model.notice = "\(url.lastPathComponent) can’t be added, because it has no app identifier."
            }
        }
        .fileDialogDefaultDirectory(.applicationDirectory)
    }

    private var runningApps: [InstalledApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { $0 != Bundle.main.bundleIdentifier && !model.options.excludedApps.contains($0) }
            .map(InstalledApp.init)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Name and icon for a bundle ID, even if the app has been deleted.
private struct InstalledApp {
    let bundleID: String
    let name: String
    let icon: NSImage

    init(bundleID: String) {
        self.bundleID = bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path(percentEncoded: false)).replacing(/\.app$/, with: "")
            icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        } else {
            name = bundleID
            icon = NSWorkspace.shared.icon(for: .application)
        }
    }
}
