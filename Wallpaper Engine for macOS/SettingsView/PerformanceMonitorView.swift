//
//  PerformanceMonitorView.swift
//  Wallpaper Engine for macOS
//
//  Detailed performance monitoring panel for the settings page.
//  Displays four metric cards (Resident Memory, CPU Usage, GPU Memory, FPS)
//  and a stage breakdown list sorted descending by percentage.
//
//  Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 4.4, 4.5
//

import SwiftUI

struct PerformanceMonitorView: View {
    @ObservedObject var monitor: PerformanceMonitor
    /// Binding to control the floating window visibility from the settings panel.
    var onToggleFloatingWindow: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // MARK: - Metric Cards

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                MetricCard(
                    title: "内存",
                    value: "\(Int(monitor.residentMemoryMB))",
                    unit: "MB",
                    icon: "memorychip"
                )
                MetricCard(
                    title: "CPU 使用率",
                    value: String(format: "%.1f", monitor.cpuUsagePercent),
                    unit: "%",
                    icon: "cpu"
                )
                MetricCard(
                    title: "GPU 内存",
                    value: "\(Int(monitor.gpuMemoryMB))",
                    unit: "MB",
                    icon: "memorychip.fill"
                )
                MetricCard(
                    title: "帧率",
                    value: "\(monitor.fps)",
                    unit: "FPS",
                    icon: "gauge.with.dots.needle.33percent"
                )
                MetricCard(
                    title: "GPU 帧耗时 P95",
                    value: String(format: "%.2f", monitor.gpuFrameP95MS),
                    unit: "ms",
                    icon: "waveform.path.ecg"
                )
                MetricCard(
                    title: "GPU 提交",
                    value: String(format: "%.1f", monitor.commandBuffersPerSecond),
                    unit: "/s",
                    icon: "square.stack.3d.up"
                )
            }

            // MARK: - Stage Breakdown
            if !monitor.stageBreakdown.isEmpty {
                Divider()

                Text("渲染阶段")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                VStack(spacing: 8) {
                    ForEach(monitor.stageBreakdown, id: \.stage) { entry in
                        StageRow(stage: entry.stage, percentage: entry.percentage)
                    }
                }
            }

            // MARK: - Floating Window Toggle
            Divider()

            Button(action: {
                onToggleFloatingWindow?()
            }) {
                HStack {
                    Image(systemName: "macwindow.on.rectangle")
                    Text(monitor.floatingVisible ? LocalizedStringKey("Hide Floating Window") : LocalizedStringKey("Show Floating Window"))
                }
            }
            .buttonStyle(.bordered)
        }
        .padding()
    }
}

// MARK: - Metric Card

/// A single metric display card with icon, title, value, and unit.
private struct MetricCard: View {
    let title: LocalizedStringKey
    let value: String
    let unit: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .foregroundColor(.secondary)
                    .font(.caption)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title2)
                    .fontWeight(.medium)
                    .monospacedDigit()
                Text(unit)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
    }
}

// MARK: - Stage Row

/// A single row in the stage breakdown list showing name, bar, and percentage.
private struct StageRow: View {
    let stage: RenderStage
    let percentage: Double

    var body: some View {
        HStack(spacing: 8) {
            Text(stage.rawValue)
                .font(.callout)
                .frame(width: 110, alignment: .leading)

            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.3))
                    .frame(width: max(0, geo.size.width * percentage / 100.0))
            }
            .frame(height: 8)

            Text(String(format: "%.1f%%", percentage))
                .font(.callout)
                .monospacedDigit()
                .frame(width: 55, alignment: .trailing)
        }
    }
}
