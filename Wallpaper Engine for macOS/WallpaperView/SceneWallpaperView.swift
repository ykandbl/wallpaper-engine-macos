//
//  SceneWallpaperView.swift
//  Wallpaper Engine for macOS
//
//  SwiftUI view that hosts a MetalKit MTKView for rendering
//  Wallpaper Engine scene wallpapers. Uses NSViewRepresentable
//  to bridge MTKView into SwiftUI.
//
//  Validates: Requirements 8.1, 8.2, 9.4
//

import SwiftUI
import MetalKit
import AppKit
import QuartzCore

struct SceneWallpaperView: View {
    @ObservedObject var viewModel: SceneWallpaperViewModel

    var body: some View {
        ZStack {
            ForEach(viewModel.renderLayers) { layer in
                SceneMetalView(
                    renderer: layer.renderer,
                    isPresented: layer.isPresented,
                    onPresentationApplied: {
                        viewModel.acknowledgePresentation(of: layer.id)
                    }
                )
                    .id(layer.id)
                    .zIndex(layer.isPresented ? 1 : 0)
                    .allowsHitTesting(layer.isPresented)
            }

            // A black fallback is needed only on initial launch when there is
            // no successfully-presented scene. During scene-to-scene loading,
            // the old live Metal layer remains on top instead.
            if !viewModel.transitionState.hasVisibleWallpaper {
                SceneWallpaperFallbackView(error: viewModel.loadError)
                    .zIndex(2)
            }
        }
        .transaction { transaction in
            transaction.animation = nil
        }
    }
}

/// NSViewRepresentable wrapping MTKView.
private struct SceneMetalView: NSViewRepresentable {
    let renderer: SceneRenderer
    let isPresented: Bool
    let onPresentationApplied: @MainActor () -> Void

    final class Coordinator {
        weak var renderer: SceneRenderer?
        var didSchedulePresentationAcknowledgement = false
        var onPresentationApplied: @MainActor () -> Void

        init(
            renderer: SceneRenderer,
            onPresentationApplied: @escaping @MainActor () -> Void
        ) {
            self.renderer = renderer
            self.onPresentationApplied = onPresentationApplied
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            renderer: renderer,
            onPresentationApplied: onPresentationApplied
        )
    }

    func makeNSView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.device = MTLCreateSystemDefaultDevice()
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.preferredFramesPerSecond = renderer.targetFPS
        mtkView.isPaused = renderer.isPaused
        mtkView.enableSetNeedsDisplay = false
        mtkView.clearColor = MTLClearColorMake(0, 0, 0, 1)
        mtkView.wantsLayer = true
        mtkView.layer?.backgroundColor = NSColor.black.cgColor

        renderer.mtkView = mtkView
        schedulePresentationAcknowledgementIfNeeded(context.coordinator)
        return mtkView
    }

    func updateNSView(_ mtkView: MTKView, context: Context) {
        context.coordinator.onPresentationApplied = onPresentationApplied
        if renderer.mtkView !== mtkView {
            renderer.mtkView = mtkView
        }
        schedulePresentationAcknowledgementIfNeeded(context.coordinator)
    }

    private func schedulePresentationAcknowledgementIfNeeded(
        _ coordinator: Coordinator
    ) {
        guard isPresented,
              !coordinator.didSchedulePresentationAcknowledgement else { return }
        coordinator.didSchedulePresentationAcknowledgement = true

        // SwiftUI has now reconciled the promoted view. Defer to the next main
        // queue turn and flush the enclosing Core Animation transaction before
        // allowing the view model to reclaim the old CAMetalLayer.
        DispatchQueue.main.async {
            CATransaction.flush()
            coordinator.onPresentationApplied()
        }
    }

    static func dismantleNSView(_ mtkView: MTKView, coordinator: Coordinator) {
        guard let renderer = coordinator.renderer,
              renderer.mtkView === mtkView else { return }
        mtkView.isPaused = true
        mtkView.delegate = nil
        renderer.mtkView = nil
    }
}

/// Fallback view shown when loading fails or assets not configured.
struct SceneWallpaperFallbackView: View {
    let error: SceneRendererError?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48))
                .foregroundColor(.secondary)

            if let error = error {
                Text(error.localizedDescription)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            } else {
                Text("场景壁纸加载中...")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
