import SwiftUI
import ServiceManagement

struct GeneralPage: View {
    @Binding var draft: SettingsDraft

    var body: some View {
        Form {
            Section("Startup & Appearance") {
                Toggle("Start with macOS", isOn: $draft.settings.autoStart)
                if SMAppService.mainApp.status == .requiresApproval {
                    Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Picker("Theme", selection: $draft.settings.appearance) {
                    Text("System Default").tag(GSAppearance.followSystem)
                    Text("Light").tag(GSAppearance.light)
                    Text("Dark").tag(GSAppearance.dark)
                }
                Toggle("Animate GIF previews", isOn: $draft.animatePreviews)
                Toggle("Match the menu bar to video and web wallpapers", isOn: $draft.settings.adjustMenuBarTint)
            }
            Section {
                LabeledContent("Wallpaper Engine assets") {
                    Button("Choose Folder…") {
                        if let path = AssetFolderPicker.choose() { draft.settings.weAssetsPath = path }
                    }
                }
                if let path = draft.settings.weAssetsPath, !path.isEmpty {
                    HStack {
                        Text(verbatim: path).lineLimit(2).truncationMode(.middle).help(path).textSelection(.enabled)
                        Spacer()
                        Button("Clear Path") { draft.settings.weAssetsPath = nil }
                    }.font(.callout)
                } else {
                    Text("Choose the assets folder from Windows for scenes that need shared files.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            } header: { Text("Scene Resources") }
            Section("Diagnostics") {
                Toggle("Log detailed playback events", isOn: Binding(
                    get: { draft.settings.logLevel == .verbose },
                    set: { draft.settings.logLevel = $0 ? .verbose : .none }
                ))
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
enum AssetFolderPicker {
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Select the assets folder copied from Wallpaper Engine on Windows.")
        if panel.runModal() == .OK, let url = panel.url {
            guard let root = AssetResolver.sharedRoot(in: url) else {
                let alert = NSAlert()
                alert.messageText = String(localized: "Choose the assets folder")
                alert.informativeText = String(localized: "The selected folder must contain a readable shaders directory.")
                alert.runModal()
                return nil
            }
            return root.path
        }
        return nil
    }
}
