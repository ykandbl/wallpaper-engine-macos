//
//  GifImage.swift
//  Wallpaper Engine for macOS
//
//  Created by Haren on 2023/8/15.
//

import Cocoa
import SwiftUI

struct GifImage: NSViewRepresentable {
    private struct LoadedImage: @unchecked Sendable {
        let image: NSImage
        let estimatedCost: Int
    }

    private static let imageCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()
    
    var gifName: String?
    var gifUrl: URL?
    
    var isResizable: Bool = false
    var contentMode: ContentMode = .fill
    
    var animates: Bool
    
    init(_ gifName: String, animates: Bool = true) {
        self.gifName = gifName
        self.animates = animates
    }
    
    init(contentsOf url: URL?, animates: Bool = true) {
        self.gifUrl = url
        self.animates = animates
    }

    final class Coordinator {
        var loadedURL: URL?
        var loadTask: Task<Void, Never>?

        deinit {
            loadTask?.cancel()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    func makeNSView(context: Context) -> NSImageView {
        let nsView = NSImageView()
        
        nsView.canDrawSubviewsIntoLayer = true
        nsView.imageScaling = .scaleProportionallyUpOrDown
        nsView.animates = animates
        updateImage(nsView, coordinator: context.coordinator)
        updateSizing(nsView)
        return nsView
    }
    
    func updateNSView(_ nsView: NSImageView, context: Context) {
        nsView.animates = animates
        updateImage(nsView, coordinator: context.coordinator)
        updateSizing(nsView)
    }

    static func dismantleNSView(
        _ nsView: NSImageView,
        coordinator: Coordinator
    ) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        nsView.image = nil
    }
    
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        if !self.isResizable {
            return nsView.sizeThatFits(nsView.frame.size)
        } else {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }
    }
    
    private var sourceURL: URL? {
        if let gifName {
            return Bundle.main.url(forResource: gifName, withExtension: "gif")
        }
        return gifUrl
    }

    private func updateImage(
        _ nsView: NSImageView,
        coordinator: Coordinator
    ) {
        let url = sourceURL
        guard coordinator.loadedURL != url || nsView.image == nil && url == nil else { return }
        coordinator.loadTask?.cancel()
        coordinator.loadedURL = url

        guard let url else {
            nsView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            return
        }
        if let cached = Self.imageCache.object(forKey: url as NSURL) {
            nsView.image = cached
            return
        }
        nsView.image = nil

        // Reading and parsing animated previews can take long enough to stop
        // both SwiftUI and the desktop MTKView because they share MainActor.
        // Only the final NSImageView assignment belongs on the main thread.
        coordinator.loadTask = Task { @MainActor [weak nsView, weak coordinator] in
            let loaded = await Task.detached(priority: .utility) {
                Self.loadImage(at: url)
            }.value
            guard !Task.isCancelled,
                  let nsView,
                  let coordinator,
                  coordinator.loadedURL == url else {
                return
            }
            guard let loaded else {
                nsView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
                return
            }
            Self.imageCache.setObject(
                loaded.image,
                forKey: url as NSURL,
                cost: loaded.estimatedCost
            )
            nsView.image = loaded.image
        }
    }

    nonisolated private static func loadImage(at url: URL) -> LoadedImage? {
        guard !Task.isCancelled,
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              !Task.isCancelled,
              let image = NSImage(data: data) else {
            return nil
        }
        let gifRep = image.representations.first as? NSBitmapImageRep
        gifRep?.setProperty(.loopCount, withValue: 0)
        let estimatedCost = image.representations.first.map {
            max(1, $0.pixelsWide) * max(1, $0.pixelsHigh) * 4
        } ?? 1
        return LoadedImage(image: image, estimatedCost: estimatedCost)
    }

    private func updateSizing(_ nsView: NSImageView) {
        if self.isResizable {
            switch self.contentMode {
            case .fill:
                nsView.imageScaling = .scaleAxesIndependently
            case .fit:
                nsView.imageScaling = .scaleProportionallyUpOrDown
            }
        }
    }
    
    func resizable(capInsets: EdgeInsets = EdgeInsets(), resizingMode: Image.ResizingMode = .stretch) -> Self {
        var view = self
        view.isResizable = true
        return view
    }
    
    func aspectRatio(_ aspectRatio: CGFloat? = nil, contentMode: ContentMode) -> Self {
        var view = self
        view.contentMode = contentMode
        return view
    }
}
