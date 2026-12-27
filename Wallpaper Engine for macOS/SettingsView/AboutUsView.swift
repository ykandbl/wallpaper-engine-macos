import SwiftUI

extension AppDelegate {
    @MainActor @objc func showAboutUs() { presentSettings(.updates) }
}

@MainActor
struct AboutUsView: View {
    @Binding var automatic: Bool
    @ObservedObject private var updates = UpdateService.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 66, height: 66)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "Wallpaper Engine").font(.title2.bold())
                        Text("Native scene renderer · Community project")
                        Text(verbatim: version).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Software Updates") {
                Toggle("Automatically check for updates", isOn: $automatic).disabled(!updates.ready)
                HStack {
                    if updates.checking { ProgressView().controlSize(.small) }
                    if let date = updates.lastCheck {
                        VStack(alignment: .leading) {
                            Text("Last checked").font(.caption).foregroundStyle(.secondary)
                            Text(date, format: .dateTime.year().month().day().hour().minute())
                        }
                    } else { Text("Not checked yet").foregroundStyle(.secondary) }
                    Spacer()
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .disabled(!updates.ready || !updates.canCheck || updates.checking)
                }
                if let message = updates.message { Text(message).foregroundStyle(.secondary) }
                Link("View Releases", destination: UpdateService.releases)
            }
            Section {
                Link("Project on GitHub", destination: UpdateService.releases.deletingLastPathComponent())
                LabeledContent("Earlier player by") {
                    Link("@haren724", destination: URL(string: "https://github.com/haren724/wallpaper-player-mac")!)
                }
            }
        }.formStyle(.grouped)
    }
}
