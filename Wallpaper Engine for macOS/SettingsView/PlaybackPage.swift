import SwiftUI

struct PlaybackPage: View {
    @Binding var settings: GlobalSettings
    @State private var showLimits = false

    private func playback(_ title: LocalizedStringKey, _ value: Binding<GSPlayback>) -> some View {
        Picker(title, selection: value) {
            Text("Keep Running").tag(GSPlayback.keepRunning)
            Text("Mute").tag(GSPlayback.mute)
            Text("Pause").tag(GSPlayback.pause)
            Text("Stop and Free Memory").tag(GSPlayback.stop)
        }
    }

    private func cap(_ title: LocalizedStringKey, _ limit: Binding<PerformanceCapSettings>) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.headline)
            FPSControl(title: "Maximum frame rate", value: limit.fpsCap)
            RenderScalePicker(label: "Maximum resolution", value: limit.qualityCap)
        }.padding(.vertical, 4)
    }

    var body: some View {
        Form {
            Section("Playback Rules") {
                Picker("When Another App Is Focused", selection: $settings.powerControl.focusLostBehavior) {
                    Text("Keep Running").tag(FocusLostBehavior.continueRunning)
                    Text("Mute").tag(FocusLostBehavior.mute)
                    Text("Pause").tag(FocusLostBehavior.pause)
                    Text("Stop and Free Memory").tag(FocusLostBehavior.stop)
                }
                playback("Another app is full screen", $settings.otherApplicationFullscreen)
                playback("Display asleep", $settings.displayAsleep)
                Toggle("Pause when the desktop is covered", isOn: $settings.powerControl.pauseWhenOccluded)
                    .disabled(settings.powerControl.focusLostBehavior == .continueRunning)
                if settings.powerControl.focusLostBehavior == .continueRunning {
                    Text("Keep Running takes priority when another app covers the desktop.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Power Management") {
                Toggle("Limit rendering when the Mac gets hot", isOn: $settings.powerControl.autoThrottleOnThermal)
                Toggle("Limit rendering in Low Power Mode", isOn: $settings.powerControl.autoThrottleOnLowPower)
                if settings.powerControl.autoThrottleOnThermal || settings.powerControl.autoThrottleOnLowPower {
                    DisclosureGroup("Frame rate and resolution limits", isExpanded: $showLimits) {
                        if settings.powerControl.autoThrottleOnThermal {
                            cap("Warm", $settings.powerControl.caps.thermalFair)
                            cap("Hot", $settings.powerControl.caps.thermalSerious)
                            cap("Critical", $settings.powerControl.caps.thermalCritical)
                        }
                        if settings.powerControl.autoThrottleOnLowPower {
                            cap("Low Power Mode", $settings.powerControl.caps.lowPower)
                        }
                    }
                }
            }
        }.formStyle(.grouped)
    }
}
