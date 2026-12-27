import SwiftUI

struct RenderScalePicker: View {
    let label: LocalizedStringKey
    @Binding var value: RenderQuality

    var body: some View {
        // Old presets can contain Ultra. Both Ultra and High render at 1x.
        Picker(label, selection: Binding(get: { value == .ultra ? .high : value }, set: { value = $0 })) {
            Text(verbatim: "50%").tag(RenderQuality.low)
            Text(verbatim: "75%").tag(RenderQuality.medium)
            Text(verbatim: "100%").tag(RenderQuality.high)
        }
    }
}

struct FPSControl: View {
    let title: LocalizedStringKey
    @Binding var value: Int

    var body: some View {
        LabeledContent(title) {
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                   in: Double(PowerControlSettings.minimumTargetFPS)...Double(PowerControlSettings.maximumTargetFPS)).frame(maxWidth: 156).accessibilityLabel(Text(title))
            Text(verbatim: "\(value) FPS").monospacedDigit().frame(width: 58, alignment: .trailing)
        }
    }
}

struct PerformancePage: View {
    @Binding var settings: GlobalSettings
    let previewGain: (Int) -> Void

    var body: some View {
        Form {
            Section {
                Picker("Rendering mode", selection: $settings.powerControl.sceneOptimizationMode) {
                    Text("Energy Saving").tag(SceneOptimizationMode.energySaving)
                    Text("Pixel Exact").tag(SceneOptimizationMode.pixelExact)
                }
                .pickerStyle(.segmented)
                Text(settings.powerControl.sceneOptimizationMode == .energySaving
                     ? LocalizedStringKey("Reduces GPU work in compatible scenes.")
                     : LocalizedStringKey("Uses the original rendering path at your chosen resolution."))
                    .font(.callout).foregroundStyle(.secondary)
                FPSControl(title: "Frame rate", value: $settings.powerControl.targetFPS)
                RenderScalePicker(label: "Render resolution", value: $settings.powerControl.renderQuality)
            } header: { Text("Scene Rendering") }

            Section("Detail") {
                Picker("Particle Quality", selection: $settings.powerControl.particleQuality) {
                    Text("Low").tag(ParticleQuality.low)
                    Text("Medium").tag(ParticleQuality.medium)
                    Text("High").tag(ParticleQuality.high)
                    Text("Ultra").tag(ParticleQuality.ultra)
                }
                Toggle("Reduce texture resolution", isOn: Binding(
                    get: { settings.textureResolution == .highPerformance },
                    set: { settings.textureResolution = $0 ? .highPerformance : .automatic }
                ))
                Text("Uses smaller textures when available to reduce GPU memory use.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("Audio Visualization") {
                LabeledContent("Input gain") {
                    Slider(value: Binding(
                        get: { Double(settings.resolvedAudioInputVolumePercent) },
                        set: { settings.audioInputVolume = WEAudioSpectrumCalibration.clampedInputVolumePercent(Int($0.rounded()))
                               previewGain(settings.resolvedAudioInputVolumePercent) }
                    ), in: Double(WEAudioSpectrumCalibration.minimumInputVolumePercent)...Double(WEAudioSpectrumCalibration.maximumInputVolumePercent)).frame(maxWidth: 200).accessibilityLabel(Text("Input gain"))
                    Text(verbatim: "\(settings.resolvedAudioInputVolumePercent)%").monospacedDigit()
                        .frame(width: 49, alignment: .trailing)
                }
                Text("Changes how strongly scenes react to sound, not your system volume.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }.formStyle(.grouped)
    }
}
