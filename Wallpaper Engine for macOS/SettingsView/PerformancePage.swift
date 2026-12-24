//
//  PerformancePage.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/12.
//

import SwiftUI

struct PerformancePage: SettingsPage {
    @ObservedObject var viewModel: GlobalSettingsViewModel
    
    init(globalSettings viewModel: GlobalSettingsViewModel) {
        self.viewModel = viewModel
    }
    
    /// `Slider` requires `Binding<Double>`, but `targetFPS` is `Int`
    /// (R1.6 / R3.4). This adapter snaps writes back to `Int` via
    /// `Int($0.rounded())` so the slider emits integer steps only.
    private var targetFPSDoubleBinding: Binding<Double> {
        Binding<Double>(
            get: { Double(viewModel.settings.powerControl.targetFPS) },
            set: {
                viewModel.settings.powerControl.targetFPS =
                    PowerControlSettings.clampTargetFPS(Int($0.rounded()))
            }
        )
    }

    /// One row of the Advanced Throttle Limits disclosure (R15.7):
    /// label + help icon + FPS stepper + quality picker.
    @ViewBuilder
    private func capRow(
        label: LocalizedStringKey,
        descriptionKey: String,
        fpsBinding: Binding<Int>,
        qualityBinding: Binding<RenderQuality>
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.callout)
                .frame(width: 140, alignment: .leading)
            HelpPopover(descriptionKey: descriptionKey)

            Stepper(
                value: fpsBinding,
                in: PowerControlSettings.minimumTargetFPS...PowerControlSettings.maximumTargetFPS,
                step: 1
            ) {
                Text("\(fpsBinding.wrappedValue) FPS")
                    .monospacedDigit()
                    .frame(width: 70, alignment: .leading)
            }

            Picker("", selection: qualityBinding) {
                Text("Low").tag(RenderQuality.low)
                Text("Medium").tag(RenderQuality.medium)
                Text("High").tag(RenderQuality.high)
                Text("Ultra").tag(RenderQuality.ultra)
            }
            .labelsHidden()
            .frame(width: 110)

            Spacer()
        }
    }
    
    var body: some View {
        Form {
            // MARK: Playback
            Section {
                HStack {
                    Picker("Other Application Fullscreen:", selection: $viewModel.settings.otherApplicationFullscreen) {
                        Text("Keep Running").tag(GSPlayback.keepRunning)
                        Text("Mute").tag(GSPlayback.mute)
                        Text("Pause").tag(GSPlayback.pause)
                        Text("Stop and Free Memory").tag(GSPlayback.stop)
                    }
                    HelpPopover(descriptionKey: "settings.help.otherApplicationFullscreen")
                }
                
                HStack {
                    Picker("Other Application Playing Audio (not implemented):", selection: $viewModel.settings.otherApplicationPlayingAudio) {
                        Text("Keep Running").tag(GSPlayback.keepRunning)
                        Text("Mute").tag(GSPlayback.mute)
                        Text("Pause").tag(GSPlayback.pause)
                    }
                    .disabled(true)
                    HelpPopover(descriptionKey: "settings.help.otherApplicationPlayingAudio")
                }
                
                HStack {
                    Picker("Display asleep", selection: $viewModel.settings.displayAsleep) {
                        Text("Keep Running").tag(GSPlayback.keepRunning)
                        Text("Pause").tag(GSPlayback.pause)
                        Text("Stop and Free Memory").tag(GSPlayback.stop)
                    }
                    HelpPopover(descriptionKey: "settings.help.displayAsleep")
                }

                // Focus-Lost Behavior picker — placed in the Playback
                // section alongside the other "when X happens" rules.
                // Mirrors mouseFocusLostBehavior is already wired via
                // PowerControlDispatcher; this picker is the user entry
                // point for "when another app takes focus".
                HStack {
                    Picker("When Another App Is Focused", selection: $viewModel.settings.powerControl.focusLostBehavior) {
                        Text("Continue Running").tag(FocusLostBehavior.continueRunning)
                        Text("Mute").tag(FocusLostBehavior.mute)
                        Text("Pause").tag(FocusLostBehavior.pause)
                        Text("Stop and Free Memory").tag(FocusLostBehavior.stop)
                    }
                    HelpPopover(descriptionKey: "settings.help.focusLostBehavior")
                }

                HStack {
                    Text("Application Rules")
                    HelpPopover(descriptionKey: "settings.help.applicationRules")
                    Spacer()
                    Button {
                        
                    } label: {
                        Text("Edit").frame(width: 100)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
                }
            } header: {
                Label("Playback", systemImage: "play.fill")
            }
            
            // MARK: Power Control (R12.1, R12.2)
            //
            // Replaces three legacy controls: the FPS slider (R3.6), the
            // Low/Medium/High/Ultra Quality button row (R4.3), and the
            // "Other Application Focused" picker (R6.3). All bindings target
            // `viewModel.settings.powerControl.*`.
            Section {
                // 1. Target Frame Rate slider (R3.1–R3.5)
                HStack {
                    Text("Target Frame Rate")
                    HelpPopover(descriptionKey: "settings.help.targetFPS")
                    Spacer()
                    Slider(
                        value: targetFPSDoubleBinding,
                        in: Double(PowerControlSettings.minimumTargetFPS)...Double(PowerControlSettings.maximumTargetFPS),
                        step: 1
                    )
                        .frame(width: 200)
                    Text("\(viewModel.settings.powerControl.targetFPS) FPS")
                        .frame(width: 70, alignment: .trailing)
                        .monospacedDigit()
                }
                Text("Frame rate applies immediately to the active Scene wallpaper; video and image wallpapers ignore this value.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Toggle(
                    "Pause when wallpaper is fully hidden",
                    isOn: $viewModel.settings.powerControl.pauseWhenOccluded
                )
                .help("Pause rendering and media only when AppKit reports that no part of the wallpaper window is visible.")

                // 2. Render Quality picker (R4.1–R4.5)
                HStack {
                    Picker("Render Quality", selection: $viewModel.settings.powerControl.renderQuality) {
                        Text("Low").tag(RenderQuality.low)
                        Text("Medium").tag(RenderQuality.medium)
                        Text("High").tag(RenderQuality.high)
                        Text("Ultra").tag(RenderQuality.ultra)
                    }
                    HelpPopover(descriptionKey: "settings.help.renderQuality")
                }
                Text("Render quality applies immediately to the active Scene wallpaper; saving reloads its render resources.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                
                // 3. Particle Quality picker + hint (R5.1–R5.5)
                HStack {
                    Picker("Particle Quality", selection: $viewModel.settings.powerControl.particleQuality) {
                        Text("Low").tag(ParticleQuality.low)
                        Text("Medium").tag(ParticleQuality.medium)
                        Text("High").tag(ParticleQuality.high)
                        Text("Ultra").tag(ParticleQuality.ultra)
                    }
                    HelpPopover(descriptionKey: "settings.help.particleQuality")
                }
                Text("Particle quality applies after saving and reloading the active Scene wallpaper.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                
                // 5. Auto-throttle on Thermal toggle (R8.1)
                HStack {
                    Toggle("Auto-throttle based on thermal state",
                           isOn: $viewModel.settings.powerControl.autoThrottleOnThermal)
                    HelpPopover(descriptionKey: "settings.help.autoThrottleOnThermal")
                    Spacer()
                }
                
                // 6. Auto-throttle on Low Power Mode toggle (R9.1)
                HStack {
                    Toggle("Auto-throttle on Low Power Mode",
                           isOn: $viewModel.settings.powerControl.autoThrottleOnLowPower)
                    HelpPopover(descriptionKey: "settings.help.autoThrottleOnLowPower")
                    Spacer()
                }

                // 7. Advanced throttle limits (R15)
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        capRow(
                            label: "Thermal: Fair",
                            descriptionKey: "settings.help.cap.thermalFair",
                            fpsBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalFair.fpsCap },
                                set: {
                                    viewModel.settings.powerControl.caps.thermalFair.fpsCap =
                                        PerformanceCapSettings.clampFPS($0)
                                }
                            ),
                            qualityBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalFair.qualityCap },
                                set: { viewModel.settings.powerControl.caps.thermalFair.qualityCap = $0 }
                            )
                        )
                        capRow(
                            label: "Thermal: Serious",
                            descriptionKey: "settings.help.cap.thermalSerious",
                            fpsBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalSerious.fpsCap },
                                set: {
                                    viewModel.settings.powerControl.caps.thermalSerious.fpsCap =
                                        PerformanceCapSettings.clampFPS($0)
                                }
                            ),
                            qualityBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalSerious.qualityCap },
                                set: { viewModel.settings.powerControl.caps.thermalSerious.qualityCap = $0 }
                            )
                        )
                        capRow(
                            label: "Thermal: Critical",
                            descriptionKey: "settings.help.cap.thermalCritical",
                            fpsBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalCritical.fpsCap },
                                set: {
                                    viewModel.settings.powerControl.caps.thermalCritical.fpsCap =
                                        PerformanceCapSettings.clampFPS($0)
                                }
                            ),
                            qualityBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.thermalCritical.qualityCap },
                                set: { viewModel.settings.powerControl.caps.thermalCritical.qualityCap = $0 }
                            )
                        )
                        capRow(
                            label: "Low Power Mode",
                            descriptionKey: "settings.help.cap.lowPower",
                            fpsBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.lowPower.fpsCap },
                                set: {
                                    viewModel.settings.powerControl.caps.lowPower.fpsCap =
                                        PerformanceCapSettings.clampFPS($0)
                                }
                            ),
                            qualityBinding: Binding(
                                get: { viewModel.settings.powerControl.caps.lowPower.qualityCap },
                                set: { viewModel.settings.powerControl.caps.lowPower.qualityCap = $0 }
                            )
                        )
                        HStack {
                            Spacer()
                            Button("Reset to defaults") {
                                viewModel.settings.powerControl.caps = PerformanceCaps()
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 4) {
                        Text("Advanced Throttle Limits").font(.callout)
                        HelpPopover(descriptionKey: "settings.help.advancedThrottleLimits")
                    }
                }
            } header: {
                Label("Power Control", systemImage: "bolt.fill")
            }
            
            // MARK: Quality
            Section {
                HStack {
                    Picker(
                        "Scene Optimization",
                        selection: $viewModel.settings.powerControl.sceneOptimizationMode
                    ) {
                        Text("Energy Saving").tag(SceneOptimizationMode.energySaving)
                        Text("Pixel Exact").tag(SceneOptimizationMode.pixelExact)
                    }
                    HelpPopover(descriptionKey: "settings.help.sceneOptimizationMode")
                }
                Text("Energy Saving keeps the native display output and original aspect ratio, while removing invisible full-frame supersampling and cropping supported mask effects. Pixel Exact keeps the authored full-frame reference path.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline) {
                    Text("Scene 输出采样")
                    HelpPopover(descriptionKey: "settings.help.antiAliasing")
                    Spacer()
                    Text("固定 ×1")
                        .monospaced()
                        .foregroundStyle(.secondary)
                }
                Text("Scene 内容在输出前已经完成为单采样画面；此时再给全屏输出层套用 MSAA 不会改善场景内部边缘，只会增加 GPU 工作量，因此固定为 ×1。旧设置值仅保留用于配置兼容。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack {
                    Picker("Post-Processing (not implemented)", selection: $viewModel.settings.postProcessing) {
                        Text("Disabled").tag(GSPostProcessingQuality.disabled)
                        Text("Enabled").tag(GSPostProcessingQuality.enabled)
                        Text("Ultra").tag(GSPostProcessingQuality.ultra)
                    }
                    .disabled(true)
                    HelpPopover(descriptionKey: "settings.help.postProcessing")
                }
                HStack {
                    Picker("Texture Resolution", selection: $viewModel.settings.textureResolution) {
                        Text("High Quality").tag(GSTextureResolutionQuality.highQuality)
                        Text("High Performance").tag(GSTextureResolutionQuality.highPerformance)
                        Text("Automatic").tag(GSTextureResolutionQuality.automatic)
                    }
                    HelpPopover(descriptionKey: "settings.help.textureResolution")
                }
                HStack {
                    Text("Reflections (not implemented)")
                    HelpPopover(descriptionKey: "settings.help.reflections")
                    Spacer()
                    Toggle("Reflection", isOn: $viewModel.settings.reflections)
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(true)
                }
            } header: {
                Label("Quality", systemImage: "memorychip.fill")
                Text("Scene 画质选项。纹理分辨率保存后生效；输出采样固定为 ×1，后处理与反射尚未实现。")
            }

            // MARK: Performance Monitor (Requirement 3.6)
            if let monitor = AppDelegate.shared.performanceMonitor {
                Section {
                    PerformanceMonitorView(
                        monitor: monitor,
                        onToggleFloatingWindow: {
                            toggleFloatingWindow()
                        }
                    )
                } header: {
                    Label("性能监控", systemImage: "speedometer")
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Toggles the floating performance monitor window.
    /// Creates the window on first use, then shows/hides it.
    private func toggleFloatingWindow() {
        let delegate = AppDelegate.shared
        if let floatingWindow = delegate.floatingMonitorWindow {
            if floatingWindow.isVisible {
                floatingWindow.close()
            } else {
                floatingWindow.show()
            }
        } else if let monitor = delegate.performanceMonitor {
            let floatingWindow = FloatingMonitorWindow(monitor: monitor)
            delegate.floatingMonitorWindow = floatingWindow
            floatingWindow.show()
        }
    }
}
