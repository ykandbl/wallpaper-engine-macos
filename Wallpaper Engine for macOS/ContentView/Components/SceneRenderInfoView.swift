//
//  SceneRenderInfoView.swift
//  Wallpaper Engine for macOS
//
//  Displays the ACTUAL rendering parameters currently in use by the
//  renderer — NOT the settings panel values. This lets the user confirm
//  that quality settings have truly taken effect at the rendering level.
//

import SwiftUI

struct SceneRenderInfoView: View {
    @ObservedObject var sceneViewModel: SceneWallpaperViewModel

    var body: some View {
        // SceneRenderer deliberately is not an ObservableObject on its hot
        // path. Poll this tiny diagnostics view at 1 Hz so first-frame FBO
        // allocation and runtime fallbacks are still reflected truthfully.
        TimelineView(.periodic(from: .now, by: 1.0)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 3) {
                    Text("渲染信息 (实时)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    VStack {
                        Divider()
                            .frame(height: 1)
                            .overlay(Color.secondary.opacity(0.5))
                    }
                }

                if let renderer = sceneViewModel.renderer {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        GridRow {
                            Text("目标帧率")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text("\(renderer.targetFPS) FPS")
                                .font(.caption2)
                                .monospaced()
                        }
                        GridRow {
                            Text("实际 FBO 缩放")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(fboScaleLabel(renderer: renderer))
                                .font(.caption2)
                                .monospaced()
                        }
                        GridRow {
                            Text("场景优化")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(renderer.sceneOptimizationMode == .energySaving
                                 ? "节能（等比例）"
                                 : "像素精确")
                                .font(.caption2)
                        }
                        GridRow {
                            Text("FBO 尺寸")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(fboSizeLabel(renderer: renderer))
                                .font(.caption2)
                                .monospaced()
                        }
                        GridRow {
                            Text("输出采样")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(msaaLabel(renderer: renderer))
                                .font(.caption2)
                                .monospaced()
                        }
                        GridRow {
                            Text("纹理缩放")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(textureLabel)
                                .font(.caption2)
                                .monospaced()
                        }
                        GridRow {
                            Text("粒子质量倍率")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(particleLabel)
                                .font(.caption2)
                                .monospaced()
                        }
                    }
                } else {
                    Text("未加载")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Read from ACTUAL renderer state (not settings)

    private func fboScaleLabel(renderer: SceneRenderer) -> String {
        guard let actual = renderer.currentFullFrameRenderScale else {
            return "—（质量上限 \(Int(renderer.resolutionScale * 100))%）"
        }
        if abs(actual - renderer.resolutionScale) < 0.0001 {
            return String(format: "%.1f%%", actual * 100)
        }
        return String(
            format: "%.1f%%（质量上限 %.0f%%）",
            actual * 100,
            renderer.resolutionScale * 100
        )
    }

    private func fboSizeLabel(renderer: SceneRenderer) -> String {
        if let actual = renderer.currentFullFrameBufferSize {
            return "\(actual.width)×\(actual.height)"
        }

        return "—（尚未分配）"
    }

    private func msaaLabel(renderer: SceneRenderer) -> String {
        let current = renderer.currentPresentationMSAASampleCount
        if current != 1 {
            return "×\(current)（异常：应固定 ×1）"
        }
        return "固定 ×1（输出层 MSAA 无效）"
    }

    private var textureLabel: String {
        // Read from the actual downsample factor stored on the loader
        // during the last scene load (stored on the scene object).
        if let scene = sceneViewModel.loadedScene {
            let factor = scene.textureDownsampleFactor
            return String(format: "%.0f%%", factor * 100)
        }
        return "—"
    }

    private var particleLabel: String {
        if let scene = sceneViewModel.loadedScene {
            let mult = scene.particleQualityMultiplier
            return String(format: "×%.2f", mult)
        }
        return "—"
    }
}
