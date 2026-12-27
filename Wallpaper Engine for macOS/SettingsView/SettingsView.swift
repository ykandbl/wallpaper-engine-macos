import Cocoa
import ServiceManagement
import SwiftUI

enum SettingsPane: Int, CaseIterable {
    case general, rendering, playback, monitor, updates

    var title: LocalizedStringKey {
        switch self {
        case .general: return "General"
        case .rendering: return "Rendering"
        case .playback: return "Playback & Power"
        case .monitor: return "Performance Monitor"
        case .updates: return "About & Updates"
        }
    }

    var icon: (String, Color) {
        switch self {
        case .general: return ("gearshape.fill", .gray)
        case .rendering: return ("square.3.layers.3d", .indigo)
        case .playback: return ("bolt.fill", .green)
        case .monitor: return ("waveform.path.ecg", .orange)
        case .updates: return ("arrow.down.circle.fill", .blue)
        }
    }
}

struct SettingsDraft: Equatable {
    var settings: GlobalSettings
    var animatePreviews: Bool
    var automaticUpdates: Bool

    func needsSceneReload(comparedTo old: GlobalSettings) -> Bool {
        settings.weAssetsPath != old.weAssetsPath
            || settings.powerControl.sceneOptimizationMode != old.powerControl.sceneOptimizationMode
            || settings.powerControl.particleQuality != old.powerControl.particleQuality
            || (settings.textureResolution == .highPerformance) != (old.textureResolution == .highPerformance)
    }
}

/// One transaction per window. Only the reversible audio gain preview runs before Save.
@MainActor
final class SettingsSession: ObservableObject {
    @Published var pane: SettingsPane
    @Published var draft: SettingsDraft
    private(set) var previewedGain = false
    let initial: SettingsDraft
    var changed: Bool { draft != initial }

    init(settings: GlobalSettings, loginEnabled: Bool, automatic: Bool, pane: SettingsPane = .general) {
        var current = settings
        current.autoStart = loginEnabled
        let value = SettingsDraft(settings: current, animatePreviews: UserDefaults.standard.bool(forKey: "TestAnimates"),
                                  automaticUpdates: automatic)
        initial = value
        draft = value
        self.pane = pane
    }

    func previewGain(_ percent: Int) {
        previewedGain = true
        AppDelegate.shared.wallpaperViewModel.sceneViewModel.setAudioInputVolumePercent(percent)
    }

    func restoreDefaults() {
        var defaults = GlobalSettings()
        defaults.weAssetsPath = draft.settings.weAssetsPath
        draft = SettingsDraft(settings: defaults, animatePreviews: false, automaticUpdates: true)
        if previewedGain { previewGain(defaults.resolvedAudioInputVolumePercent) }
    }

    func commit(to model: GlobalSettingsViewModel, login: (Bool) throws -> Void,
                updates: (Bool) -> Void) throws {
        guard changed else { return }
        // Do not persist any changes if Login Items refuses the request.
        if draft.settings.autoStart != initial.settings.autoStart { try login(draft.settings.autoStart) }
        if draft.automaticUpdates != initial.automaticUpdates { updates(draft.automaticUpdates) }
        if draft.animatePreviews != initial.animatePreviews {
            UserDefaults.standard.set(draft.animatePreviews, forKey: "TestAnimates")
        }
        if draft.settings != initial.settings {
            model.settings = draft.settings
            model.save()
        }
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var session: SettingsSession
    @State private var confirmReset = false
    @State private var saveError: String?
    private var app: AppDelegate { .shared }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(SettingsPane.allCases, id: \.rawValue) { pane in
                    Button { session.pane = pane } label: {
                        HStack(spacing: 9) {
                            Image(systemName: pane.icon.0).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white).frame(width: 23, height: 23)
                                .background(pane.icon.1.gradient, in: RoundedRectangle(cornerRadius: 6))
                            Text(pane.title).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).frame(height: 38)
                        .background(session.pane == pane ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(session.pane == pane ? .isSelected : [])
                }
                Spacer()
                Button("Restore Defaults…") { confirmReset = true }
                    .buttonStyle(.link).controlSize(.small).padding(.bottom, 9)
            }
            .padding(10).frame(width: 202).background(.bar)
            Divider()
            VStack(spacing: 0) {
                Text(session.pane.title).font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.top, 18)
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    if session.changed {
                        Text("Unsaved changes").foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    Button("Cancel") { app.settingsWindow.close() }.keyboardShortcut(.cancelAction)
                    Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!session.changed)
                }
                .controlSize(.large).padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .frame(minWidth: 690, minHeight: 490)
        .alert("Restore default settings?", isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) { session.restoreDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your wallpapers and assets folder will stay in place. Click Save to apply.") }
        .alert("Could not update Login Items", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
            Button("OK", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    @ViewBuilder private var page: some View {
        switch session.pane {
        case .general: GeneralPage(draft: $session.draft)
        case .rendering: PerformancePage(settings: $session.draft.settings, previewGain: session.previewGain)
        case .playback: PlaybackPage(settings: $session.draft.settings)
        case .updates: AboutUsView(automatic: $session.draft.automaticUpdates)
        case .monitor:
            if let monitor = app.performanceMonitor {
                ScrollView { PerformanceMonitorView(monitor: monitor) { toggleMonitor(monitor) } }
                    .onAppear { monitor.settingsVisible = true }
                    .onDisappear { monitor.settingsVisible = false }
            } else { Text("Performance data is unavailable.").foregroundStyle(.secondary) }
        }
    }

    private func toggleMonitor(_ monitor: PerformanceMonitor) {
        let window = app.floatingMonitorWindow ?? FloatingMonitorWindow(monitor: monitor)
        app.floatingMonitorWindow = window
        if window.isVisible { window.close() } else { window.show() }
    }

    private func save() {
        let old = app.globalSettingsViewModel.settings
        do {
            try session.commit(to: app.globalSettingsViewModel, login: { enabled in
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            }, updates: UpdateService.shared.setAutomatic)
        } catch {
            saveError = error.localizedDescription
            return
        }
        let wallpaper = app.wallpaperViewModel
        let new = app.globalSettingsViewModel.settings
        if old != new {
            app.powerControlDispatcher?.applyCurrentSettings()
            wallpaper.sceneViewModel.setAudioInputVolumePercent(new.resolvedAudioInputVolumePercent)
            if new.adjustMenuBarTint != old.adjustMenuBarTint {
                app.setPlaceholderWallpaper(with: wallpaper.currentWallpaper)
            }
            if session.draft.needsSceneReload(comparedTo: old) { wallpaper.reloadCurrentWallpaper() }
        }
        app.settingsWindow.close()
        if new.autoStart && !session.initial.settings.autoStart && SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
