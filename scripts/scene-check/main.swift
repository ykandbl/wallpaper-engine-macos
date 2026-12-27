// Test-only entry point. Compiled in a disposable copy instead of the app's main.swift.
import AppKit
import MetalKit

@MainActor
final class SceneCheck {
    let journal = SceneDiagnostics()
    let args = CommandLine.arguments
    var presented = false

    func finish(_ status: String, _ frames: Int) -> Never {
        let state = journal.snapshot
        let signals = state.issues.map {
            ["kind": $0.code.kind.rawValue, "code": $0.code.rawValue, "context": $0.context]
        }
        let result: [String: Any] = [
            "status": status, "frames": frames, "signals": signals, "truncated": state.truncated
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
            try data.write(to: URL(fileURLWithPath: args[5]), options: .atomic)
            exit(0)
        } catch { exit(2) }
    }

    func run() async {
        guard args.count >= 6, let count = Int(args[4]), count > 0,
              let home = ProcessInfo.processInfo.environment["HOME"],
              WallpaperLibrary.directoryURL.path.hasPrefix(home + "/"),
              let device = MTLCreateSystemDefaultDevice() else { exit(2) }
        WEAudioSpectrumProvider.useMockSpectrum = true
        let quality = SceneQualityConfig(sceneOptimizationMode: args[3] == "exact" ? .pixelExact : .energySaving)
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let assets = URL(fileURLWithPath: args[2], isDirectory: true)
        do {
            let scene = try SceneLoader().load(wallpaperURL: folder, engineAssetsURL: assets,
                                               device: device, qualityConfig: quality,
                                               diagnostics: journal, progress: { _ in })
            try scene.activatePendingTextScripts()
            // No desktop, sound output, shortcuts or user preference restoration.
            // The host uses a synthetic spectrum instead of a Core Audio tap.
            let renderer = try SceneRenderer(device: device)
            let view = MTKView(frame: NSRect(x: 0, y: 0, width: 960, height: 540), device: device)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.isPaused = true
            view.framebufferOnly = false
            renderer.mtkView = view
            view.isPaused = true
            view.enableSetNeedsDisplay = false
            view.autoResizeDrawable = false
            view.drawableSize = CGSize(width: 960, height: 540)
            renderer.sceneOptimizationMode = quality.sceneOptimizationMode
            renderer.targetFPS = 30
            renderer.setScene(scene)
            view.isPaused = true
            journal.prepared(layers: scene.objects.count, effects: scene.objects.flatMap(\.effects)
                .reduce(0) { $0 + $1.passes.count }, particles: scene.particleSystems.count)
            renderer.onFirstFramePresented = { [weak self] in
                self?.presented = true
                self?.journal.presented()
            }
            for _ in 0..<count {
                autoreleasepool { renderer.draw(in: view) }
                try await Task.sleep(nanoseconds: 33_333_333)
            }
            guard await renderer.drainForCheck() else { exit(2) }
            for _ in 0..<100 where !presented { try await Task.sleep(nanoseconds: 10_000_000) }
            let drawn = Int(renderer.renderedFrameCount)
            withExtendedLifetime(window) {
                if !presented { journal.failed(timeout: true) }
                finish(presented ? (drawn >= count ? "ok" : "incomplete") : "noFrame", drawn)
            }
        } catch {
            journal.failed(reason: .classify(error))
            finish("loadFailed", 0)
        }
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in await SceneCheck().run() }
NSApplication.shared.run()
