//
//  MenuBarMonitor.swift
//  Wallpaper Engine for macOS
//
//  Manages a secondary NSStatusItem in the menu bar displaying
//  current resident memory usage. Clicking the item shows a popover
//  with all four performance metrics and stage breakdown.
//
//  Validates: Requirements 2.1, 2.2, 2.3, 2.4
//

import Cocoa
import Combine
import SwiftUI

@MainActor
public final class MenuBarMonitor {

    // MARK: - Properties

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let monitor: PerformanceMonitor
    private var cancellable: AnyCancellable?

    // MARK: - Init

    /// Creates a MenuBarMonitor bound to the given PerformanceMonitor.
    public init(monitor: PerformanceMonitor) {
        self.monitor = monitor
    }

    // MARK: - Lifecycle

    /// Creates the NSStatusItem and subscribes to memory updates.
    /// The status item remains visible while the app is running
    /// regardless of window state (Requirement 2.3).
    func setup() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = item

        // Initial title
        updateTitle()

        // Subscribe to residentMemoryMB changes via Combine
        cancellable = monitor.$residentMemoryMB
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateTitle()
            }

        // Wire button action for popover toggle
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
    }

    /// Removes the status item from the menu bar and cancels subscriptions.
    func teardown() {
        cancellable?.cancel()
        cancellable = nil
        popover?.close()
        popover = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
    }

    // MARK: - Private

    /// Updates the status item title with formatted resident memory.
    private func updateTitle() {
        let mb = Int(monitor.residentMemoryMB)
        statusItem?.button?.title = "\(mb) MB"
    }

    /// Toggles the popover showing full metrics.
    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if let popover = popover, popover.isShown {
            popover.performClose(sender)
            self.popover = nil
            return
        }

        // Always create a fresh popover so its size matches current content.
        self.popover = nil
        let pop = NSPopover()
        pop.behavior = .transient
        let hostingController = NSHostingController(
            rootView: MenuBarPopoverView(monitor: monitor)
                .onAppear { [weak monitor] in monitor?.menuVisible = true }
                .onDisappear { [weak monitor] in monitor?.menuVisible = false }
        )
        // Let the hosting controller determine its own preferred size.
        hostingController.sizingOptions = .preferredContentSize
        pop.contentViewController = hostingController
        self.popover = pop

        if let button = statusItem?.button {
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

// MARK: - Popover SwiftUI View

/// Compact SwiftUI view displayed in the menu bar popover.
/// Shows all 4 metrics and stage breakdown.
struct MenuBarPopoverView: View {
    @ObservedObject var monitor: PerformanceMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("性能监控")
                .font(.headline)

            Divider()

            // Memory
            HStack {
                Text("内存")
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(Int(monitor.residentMemoryMB)) MB")
                    .monospacedDigit()
            }

            // CPU
            HStack {
                Text("CPU")
                    .foregroundColor(.secondary)
                Spacer()
                Text(String(format: "%.1f%%", monitor.cpuUsagePercent))
                    .monospacedDigit()
            }

            // FPS
            HStack {
                Text("帧率")
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(monitor.fps)")
                    .monospacedDigit()
            }

            // Stage breakdown
            if !monitor.stageBreakdown.isEmpty {
                Divider()

                Text("渲染阶段")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                ForEach(monitor.stageBreakdown, id: \.stage) { entry in
                    HStack {
                        Text(entry.stage.rawValue)
                            .font(.caption)
                        Spacer()
                        Text(String(format: "%.1f%%", entry.percentage))
                            .font(.caption)
                            .monospacedDigit()
                    }
                }
            }
        }
        .padding()
        .frame(width: 220)
        .fixedSize(horizontal: false, vertical: true)
    }
}
