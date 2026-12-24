//
//  GeneralPage.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/12.
//

import SwiftUI

struct GeneralPage: SettingsPage {
    @ObservedObject var viewModel: GlobalSettingsViewModel
    
    init(globalSettings viewModel: GlobalSettingsViewModel) {
        self.viewModel = viewModel
    }

    private var audioInputVolumeBinding: Binding<Double> {
        Binding(
            get: {
                Double(viewModel.settings.resolvedAudioInputVolumePercent)
            },
            set: { newValue in
                let percent = WEAudioSpectrumCalibration
                    .clampedInputVolumePercent(Int(newValue.rounded()))
                viewModel.settings.audioInputVolume = percent
                AppDelegate.shared.wallpaperViewModel.sceneViewModel
                    .setAudioInputVolumePercent(percent)
            }
        )
    }
    
    var body: some View {
        Form {
            // MARK: Automatic Startup
            Section {
                HStack {
                    Toggle("Start with macOS", isOn: $viewModel.settings.autoStart)
                    HelpPopover(descriptionKey: "settings.help.autoStart")
                    Spacer()
                }
//                Toggle("Safe start after hibernation", isOn: $viewModel.settings.safeMode)
            } header: {
                Label("Automatic Startup", systemImage: "star.fill")
            }
            // MARK: Basic Setup
            Section {
                HStack {
                    Picker("Language", selection: $viewModel.settings.language) {
                        Text("Follow System").tag(GSLocalization.followSystem)
                        Text("English").tag(GSLocalization.en_US)
                        Text("Chinese Simplified").tag(GSLocalization.zh_CN)
                    }.disabled(true)
                    HelpPopover(descriptionKey: "settings.help.language")
                }
            } header: {
                Label("Basic Setup", systemImage: "gearshape.fill")
            }
            // MARK: macOS
            Section {
                HStack {
                    Toggle("Adjust Menu Bar Color", isOn: $viewModel.settings.adjustMenuBarTint)
                    HelpPopover(descriptionKey: "settings.help.adjustMenuBarTint")
                    Spacer()
                }
            } header: {
                Label("macOS", systemImage: "apple.logo")
            }
            // MARK: Appearance
            Section {
                HStack {
                    Picker("Theme", selection: $viewModel.settings.appearance) {
                        Text("Light").tag(GSAppearance.light)
                        Text("Dark").tag(GSAppearance.dark)
                        Text("Auto").tag(GSAppearance.followSystem)
                    }
                    HelpPopover(descriptionKey: "settings.help.theme")
                }
            } header: {
                Label("Appearance", systemImage: "paintpalette.fill")
            }
            // MARK: Audio
            Section {
                HStack {
                    Text("Audio visualization input volume")
                    HelpPopover(
                        descriptionKey: "settings.help.audioVisualizationInputVolume"
                    )
                    Spacer()
                    Slider(
                        value: audioInputVolumeBinding,
                        in: Double(
                            WEAudioSpectrumCalibration.minimumInputVolumePercent
                        )...Double(
                            WEAudioSpectrumCalibration.maximumInputVolumePercent
                        ),
                        step: 1
                    )
                    .frame(width: 180)
                    Text("\(viewModel.settings.resolvedAudioInputVolumePercent)%")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Toggle(isOn: $viewModel.settings.audioOutput) {
                        Text("Audio Output")
                    }.disabled(true)
                    HelpPopover(descriptionKey: "settings.help.audioOutput")
                    Spacer()
                }
                HStack {
                    Toggle(isOn: $viewModel.settings.reloadWhenChangingOutputDevice) {
                        Text("Reload when changing output device")
                    }.disabled(true)
                    HelpPopover(descriptionKey: "settings.help.reloadWhenChangingOutputDevice")
                    Spacer()
                }
            } header: {
                Label("Audio", systemImage: "speaker.3.fill")
            }
            // MARK: Video
            Section {
                HStack {
                    Picker("Video Framework", selection: $viewModel.settings.videoFramework) {
                        Text("Apple AVKit").tag(GSVideoFramework.avkit)
                    }
                    HelpPopover(descriptionKey: "settings.help.videoFramework")
                }
            } header: {
                Label("Video", systemImage: "film")
            }
            // MARK: Advanced
            Section {
                HStack {
                    Picker("Process Piority", selection: $viewModel.settings.processPiority) {
                        Text("Normal").tag(GSProcessPiority.normal)
                        Text("Below Normal").tag(GSProcessPiority.belowNormal)
                    }
                    HelpPopover(descriptionKey: "settings.help.processPriority")
                }
                HStack {
                    Toggle("Pause when VRAM is exhausted", isOn: $viewModel.settings.pauseOnVRAMExhausted)
                    HelpPopover(descriptionKey: "settings.help.pauseOnVRAMExhausted")
                    Spacer()
                }
                HStack {
                    Toggle("Restart after crashing", isOn: $viewModel.settings.restartAfterCrashing)
                    HelpPopover(descriptionKey: "settings.help.restartAfterCrashing")
                    Spacer()
                }
            } header: {
                Label("Advanced", systemImage: "wrench.and.screwdriver.fill")
            }
            // MARK: Developers
            Section {
                HStack {
                    Picker("Log Level", selection: $viewModel.settings.logLevel) {
                        Text("None").tag(GSLogLevel.none)
                        Text("Errors Only").tag(GSLogLevel.error)
                        Text("Verbose").tag(GSLogLevel.verbose)
                    }
                    HelpPopover(descriptionKey: "settings.help.logLevel")
                }
            } header: {
                Label("Developer", systemImage: "number")
            }
            // MARK: Scene Renderer
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Wallpaper Engine assets")
                            .font(.body)
                        if let path = viewModel.settings.weAssetsPath, !path.isEmpty {
                            Text(path)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Not configured")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Image(systemName: "info.circle")
                        .help("Select the assets folder copied from Wallpaper Engine on Windows.")
                    Spacer()
                    Button("Browse…") {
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
                                return
                            }
                            viewModel.settings.weAssetsPath = root.path
                        }
                    }
                    .buttonStyle(.bordered)
                }
            } header: {
                Label("Scene Renderer", systemImage: "cube.transparent")
            }
            // MARK: Reset
            Section {
                HStack {
                    Text("Reset Config")
                    HelpPopover(descriptionKey: "settings.help.resetConfig")
                    Spacer()
                    Button {
                        viewModel.settings = GlobalSettings()
                    } label: {
                        Text("Reset").frame(width: 100)
                    }
                    .tint(Color.red)
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Label("Reset", systemImage: "exclamationmark.triangle.fill")
            }
        }.formStyle(.grouped)
    }
}
