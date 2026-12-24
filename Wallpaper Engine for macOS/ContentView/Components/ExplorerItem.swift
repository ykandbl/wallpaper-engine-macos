//
//  ExplorerItem.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/25.
//

import SwiftUI

struct ExplorerItem: View {
    @AppStorage("TestAnimates") private var animates = false

    let wallpaper: WEWallpaper
    let isCurrent: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(.background)
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .overlay {
                        GifImage(contentsOf: wallpaper.previewURL, animates: animates)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    }
                    .clipped()
                    .accessibilityHidden(true)

                Text(wallpaper.project.title)
                    .font(.callout)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.secondary.opacity(0.25),
                                  lineWidth: isCurrent ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if isCurrent {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(7)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .help(wallpaper.project.title)
    }
}
