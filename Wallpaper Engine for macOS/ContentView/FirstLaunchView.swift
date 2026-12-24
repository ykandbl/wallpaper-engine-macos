//
//  FirstLaunchView.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/4.
//

import SwiftUI

struct FirstLaunchView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var globalSettingsViewModel: GlobalSettingsViewModel
    
    @State var checked = false
    
    var body: some View {
        VStack {
            VStack(spacing: 5) {
                Text("Welcome to Wallpaper Engine for macOS")
                    .font(.largeTitle)
                Divider()
            }
            .fixedSize()
            VStack {
                Group {
                    NewSection(title: "Run Wallpaper Engine scenes",
                               text: "Choose File → Import → Wallpaper from Folder and select the folder containing project.json.",
                               systemImage: "square.and.arrow.down")
                    NewSection(title: "Interactive particles",
                               text: "Move the pointer to see cursor trails and parallax in supported scenes.",
                               systemImage: "cursorarrow.motionlines",
                               imageColor: .yellow)
                    NewSection(title: "System audio visualization",
                               text: "On macOS 14.2 or later, allow audio capture to make compatible scenes react to sound.",
                               systemImage: "waveform",
                               imageColor: .red)
                    NewSection(title: "More wallpaper types",
                               text: "Import a still image directly, or choose a video or web wallpaper project.",
                               systemImage: "photo.on.rectangle",
                               imageColor: .green)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical)
                .padding(.horizontal, 50)
            }
            Button {
                UserDefaults.standard.set(!checked, forKey: "IsFirstLaunch")
                dismiss()
            } label: {
                Text("OK")
                    .frame(width: 100)
            }
            .buttonStyle(.borderedProminent)
            HStack {
                Toggle("Never show this again until next update", isOn: $checked)
                Spacer()
            }
        }
        .textSelection(.enabled)
        .padding()
        .frame(width: 600)
    }
}

extension FirstLaunchView {
    struct NewSection: View {
        var title: LocalizedStringKey
        var text: LocalizedStringKey
        var textColor: Color = .primary
        var systemImage: String
        var imageColor: Color = .accentColor
        
        var body: some View {
            HStack {
                Image(systemName: systemImage)
                    .frame(width: 50, height: 50)
                    .font(.largeTitle)
                    .foregroundStyle(imageColor)
                VStack(alignment: .leading) {
                    Text(title)
                        .foregroundStyle(textColor)
                        .font(.title2)
                        .bold()
                    Text(text)
                        .foregroundStyle(textColor)
                }
                .multilineTextAlignment(.leading)
                Spacer()
            }
        }
    }
}

extension AppDelegate {
    @objc func resetFirstLaunch() {
        UserDefaults.standard.set(true, forKey: "IsFirstLaunch")
    }
}

struct FirstLaunchView_Previews: PreviewProvider {
    static var previews: some View {
        FirstLaunchView()
    }
}
