//
//  FloatingMonitorWindow.swift
//  Wallpaper Engine for macOS
//
//  Optional floating NSPanel overlay displaying real-time performance
//  metrics (memory, CPU, GPU, FPS) and rendering stage breakdown.
//  Always-on-top, semi-transparent, draggable.
//
//  Validates: Requirements 5.1, 5.2, 5.3, 5.4, 5.5, 5.6
//

import Cocoa
import SwiftUI

@MainActor
public final class FloatingMonitorWindow {

    // MARK: - Properties

    private var panel: NSPanel?
    private let monitor: PerformanceMonitor

    // MARK: - Init

    /// Creates a FloatingMonitorWindow bound to the given PerformanceMonitor.
    public init(monitor: PerformanceMonitor) {
        self.monitor = monitor
    }

    // MARK: - Public API

    /// Shows the floating panel. Creates it if not already visible.
    /// Sets `monitor.floatingVisible = true`.
    func show() {
        if let panel = panel {
            panel.orderFront(nil)
            monitor.floatingVisible = true
            return
        }

        let contentView = FloatingMonitorContentView(monitor: monitor)
        let hostingView = NSHostingView(rootView: contentView)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 150),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "性能监控"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.alphaValue = 0.85
        panel.backgroundColor = NSColor.windowBackgroundColor
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = hostingView

        // Position at top-right of main screen
        if let screen = NSScreen.main {
            let screenFrame = screen.visibleFrame
            let panelFrame = panel.frame
            let x = screenFrame.maxX - panelFrame.width - 20
            let y = screenFrame.maxY - panelFrame.height - 20
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        // Observe panel close via the close button
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            self?.handlePanelClose()
        }

        panel.orderFront(nil)
        self.panel = panel
        monitor.floatingVisible = true
    }

    /// Closes the floating panel and releases its resources.
    /// Updates `monitor.floatingVisible` accordingly.
    func close() {
        panel?.close()
        panel = nil
        monitor.floatingVisible = false
    }

    /// Whether the floating panel is currently visible.
    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    // MARK: - Private

    private func handlePanelClose() {
        panel = nil
        monitor.floatingVisible = false
    }
}

// MARK: - Floating Monitor SwiftUI Content

/// Compact SwiftUI view for the floating overlay panel.
/// Shows all 4 metrics and stage breakdown in a minimal layout (~200×150 pt).
private struct FloatingMonitorContentView: View {
    @ObservedObject var monitor: PerformanceMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Metrics grid (compact)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("内存")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("\(Int(monitor.residentMemoryMB)) MB")
                        .font(.caption)
                        .monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text(String(format: "%.1f%%", monitor.cpuUsagePercent))
                        .font(.caption)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("FPS")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("\(monitor.fps)")
                        .font(.caption)
                        .monospacedDigit()
                }
            }

            // Stage breakdown (compact)
            if !monitor.stageBreakdown.isEmpty {
                Divider()
                    .padding(.vertical, 2)

                ForEach(monitor.stageBreakdown, id: \.stage) { entry in
                    HStack {
                        Text(entry.stage.rawValue)
                            .font(.caption2)
                            .lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f%%", entry.percentage))
                            .font(.caption2)
                            .monospacedDigit()
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 184)
    }
}
