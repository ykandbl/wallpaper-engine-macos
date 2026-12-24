//
//  WallpaperPropertiesPanel.swift
//  Wallpaper Engine for macOS
//
//  SwiftUI panel displaying user-adjustable wallpaper properties.
//  Generates controls dynamically based on property type.
//
//  Validates: Requirements 2.1-2.8, 5.1-5.5
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct WallpaperPropertiesPanel: View {
    @ObservedObject var viewModel: WallpaperPropertiesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !viewModel.hasProperties {
                emptyState
            } else {
                PropertyTableView(viewModel: viewModel) { prop in
                    AnyView(
                        propertyControl(for: prop)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    )
                }

                Divider()

                HStack {
                    Spacer()
                    Button("恢复默认值") {
                        viewModel.resetToDefaults()
                    }
                    .padding(8)
                }
            }
        }
        .frame(minWidth: 280, minHeight: 200)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack {
            Spacer()
            Text("当前壁纸无可调参数")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
            Spacer()
        }
    }

    // MARK: - Property Controls

    @ViewBuilder
    private func propertyControl(for prop: WEPropertyDescriptor) -> some View {
        switch prop.type {
        // v1 cases — preservation 3.1 / 3.11, unchanged.
        case .slider:
            sliderControl(for: prop)
        case .color:
            colorControl(for: prop)
        case .combo:
            comboControl(for: prop)
        case .bool:
            boolControl(for: prop)
        // NEW (Step 7) — Validates 2.6 / 2.7 / 2.8 / 2.9.
        case .group:
            groupHeader(for: prop)
        case .text:
            textBlock(for: prop)
        case .textinput:
            textInput(for: prop)
        case .scenetexture:
            sceneTextureControl(for: prop)
        case .usershortcut:
            userShortcutControl(for: prop)
        }
    }


    private func groupHeader(for prop: WEPropertyDescriptor) -> some View {
        Text(prop.text)
            .font(.headline)
            .foregroundColor(.primary)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func textBlock(for prop: WEPropertyDescriptor) -> some View {
        Text(prop.text)
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func textInput(for prop: WEPropertyDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
            TextField("", text: Binding(
                get: { stringValue(for: prop.id) },
                set: { newValue in
                    let clipped = String(newValue.prefix(1000))
                    viewModel.setValue(.string(clipped), forKey: prop.id)
                }
            ))
            .textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder
    private func sceneTextureControl(for prop: WEPropertyDescriptor) -> some View {
        if prop.sceneTextureIsPicker {
            VStack(alignment: .leading, spacing: 4) {
                Text(prop.text)
                    .font(.caption)
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    let selectedPath = stringValue(for: prop.id)
                    Text(selectedPath.isEmpty
                        ? "未选择图片"
                        : URL(fileURLWithPath: selectedPath).lastPathComponent)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        chooseSceneTexture(for: prop)
                    } label: {
                        Image(systemName: "photo")
                    }
                    .buttonStyle(.borderless)
                    .help("选择图片")
                    if !selectedPath.isEmpty {
                        Button {
                            viewModel.setValue(.string(""), forKey: prop.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("清除图片")
                    }
                }
            }
        } else if let link = prop.sceneTextureLink,
                  let destination = URL(string: link) {
            Link(destination: destination) {
                HStack(spacing: 5) {
                    Text(prop.text.isEmpty ? "图片内容" : prop.text)
                    Image(systemName: "arrow.up.right.square")
                }
                .font(.caption)
            }
        } else {
            Text(prop.text.isEmpty ? "图片内容" : prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseSceneTexture(for prop: WEPropertyDescriptor) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.setValue(.string(url.path), forKey: prop.id)
    }

    private func userShortcutControl(
        for prop: WEPropertyDescriptor
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                let shortcut = userShortcutValue(for: prop.id)
                Text(shortcut.file.isEmpty
                    ? "未绑定"
                    : URL(fileURLWithPath: shortcut.file).lastPathComponent)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    chooseUserShortcut(for: prop)
                } label: {
                    Image(systemName: "link")
                }
                .buttonStyle(.borderless)
                .help("选择应用或文件")
                if shortcut.isBound {
                    Button {
                        viewModel.setValue(
                            .userShortcut(
                                isBound: false,
                                commandType: "",
                                file: ""
                            ),
                            forKey: prop.id
                        )
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("清除绑定")
                }
            }
        }
    }

    private func chooseUserShortcut(for prop: WEPropertyDescriptor) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.setValue(
            .userShortcut(
                isBound: true,
                commandType: url.pathExtension.lowercased() == "app"
                    ? "application"
                    : "file",
                file: url.path
            ),
            forKey: prop.id
        )
    }

    private func sliderControl(for prop: WEPropertyDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
            HStack {
                let value = Binding(
                    get: { sliderValue(for: prop.id) },
                    set: { viewModel.setValue(.float($0), forKey: prop.id) }
                )
                let range = (prop.sliderMin ?? 0)...(prop.sliderMax ?? 1)
                if let step = prop.sliderStep, step > 0 {
                    Slider(value: value, in: range, step: step)
                } else {
                    Slider(value: value, in: range)
                }
                Text(String(
                    format: "%.*f",
                    prop.sliderPrecision ?? 2,
                    sliderValue(for: prop.id)
                ))
                    .font(.caption)
                    .monospacedDigit()
                    .frame(minWidth: 56, alignment: .trailing)
            }
        }
    }

    private func colorControl(for prop: WEPropertyDescriptor) -> some View {
        HStack {
            Text(prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            ColorPicker("", selection: Binding(
                get: { colorValue(for: prop.id) },
                set: { newColor in
                    // Convert SwiftUI Color → NSColor → RGB components
                    let nsColor = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor(newColor)
                    let r = Double(nsColor.redComponent)
                    let g = Double(nsColor.greenComponent)
                    let b = Double(nsColor.blueComponent)
                    viewModel.setValue(.color(r: r, g: g, b: b), forKey: prop.id)
                }
            ))
            .labelsHidden()
        }
    }

    private func comboControl(for prop: WEPropertyDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(prop.text)
                .font(.caption)
                .foregroundColor(.secondary)
            Picker("", selection: Binding(
                get: { stringValue(for: prop.id) },
                set: { viewModel.setValue(.string($0), forKey: prop.id) }
            )) {
                if let options = prop.comboOptions {
                    ForEach(options) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
            }
            .labelsHidden()
        }
    }

    private func boolControl(for prop: WEPropertyDescriptor) -> some View {
        Toggle(prop.text, isOn: Binding(
            get: { boolValue(for: prop.id) },
            set: { viewModel.setValue(.bool($0), forKey: prop.id) }
        ))
        .font(.caption)
    }

    // MARK: - Value Accessors

    private func sliderValue(for key: String) -> Double {
        if case .float(let v) = viewModel.currentValues[key] { return v }
        return 0
    }

    private func colorValue(for key: String) -> Color {
        if case .color(let r, let g, let b) = viewModel.currentValues[key] {
            return Color(red: r, green: g, blue: b)
        }
        return .white
    }

    private func stringValue(for key: String) -> String {
        if case .string(let v) = viewModel.currentValues[key] { return v }
        if case .int(let v) = viewModel.currentValues[key] { return String(v) }
        return ""
    }

    private func boolValue(for key: String) -> Bool {
        if case .bool(let v) = viewModel.currentValues[key] { return v }
        return false
    }

    private func userShortcutValue(
        for key: String
    ) -> (isBound: Bool, file: String) {
        if case .userShortcut(let isBound, _, let file) = viewModel.currentValues[key] {
            return (isBound, file)
        }
        return (false, "")
    }
}

/// AppKit-backed, row-reusing property list.
///
/// SwiftUI's ScrollView/List still asks the entire dynamic view graph to
/// participate in layout while a large scene property panel is moving. That
/// work runs on the same main actor as MTKViewDelegate.draw(in:), so a long
/// layout directly becomes a visible wallpaper frame gap. NSTableView keeps
/// only the rows near the viewport hosted and reuses their views as the user
/// scrolls. The controls themselves remain SwiftUI views, preserving all
/// existing bindings and accessibility behavior.
private struct PropertyTableView: NSViewRepresentable {
    @ObservedObject var viewModel: WallpaperPropertiesViewModel
    let rowBuilder: (WEPropertyDescriptor) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, rowBuilder: rowBuilder)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = NSTableView()
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("property"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tableView = nsView.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let modelChanged = coordinator.viewModel !== viewModel
        let visiblePropertiesChanged =
            coordinator.visibleProperties != viewModel.visibleProperties
        coordinator.viewModel = viewModel
        coordinator.rowBuilder = rowBuilder

        // `currentValues` is published for every control update, including
        // every tick of a slider drag. Reloading the table here tears down the
        // active tracking view and reconstructs every visible SwiftUI host.
        // The hosted rows observe the model directly, so a reload is only
        // necessary when the model identity or row structure changes.
        if modelChanged || visiblePropertiesChanged {
            coordinator.visibleProperties = viewModel.visibleProperties
            tableView.reloadData()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var viewModel: WallpaperPropertiesViewModel
        var rowBuilder: (WEPropertyDescriptor) -> AnyView
        var visibleProperties: [WEPropertyDescriptor]
        weak var tableView: NSTableView?

        init(
            viewModel: WallpaperPropertiesViewModel,
            rowBuilder: @escaping (WEPropertyDescriptor) -> AnyView
        ) {
            self.viewModel = viewModel
            self.rowBuilder = rowBuilder
            self.visibleProperties = viewModel.visibleProperties
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            visibleProperties.count
        }

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard visibleProperties.indices.contains(row) else {
                return nil
            }

            let identifier = NSUserInterfaceItemIdentifier("property-cell")
            let cell: PropertyHostingCell
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self)
                as? PropertyHostingCell {
                cell = reused
            } else {
                cell = PropertyHostingCell()
                cell.identifier = identifier
            }

            let rootView = AnyView(PropertyObservedRow(
                viewModel: viewModel,
                property: visibleProperties[row],
                rowBuilder: rowBuilder
            ))
            if let hostingView = cell.hostingView {
                hostingView.rootView = rootView
            } else {
                let hostingView = NSHostingView(rootView: rootView)
                hostingView.translatesAutoresizingMaskIntoConstraints = false
                cell.hostingView = hostingView
                cell.addSubview(hostingView)
                NSLayoutConstraint.activate([
                    hostingView.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    hostingView.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                    hostingView.topAnchor.constraint(equalTo: cell.topAnchor),
                    hostingView.bottomAnchor.constraint(equalTo: cell.bottomAnchor)
                ])
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard visibleProperties.indices.contains(row) else {
                return 42
            }
            switch visibleProperties[row].type {
            case .group:
                return 34
            case .text:
                return 72
            case .slider, .combo, .textinput, .scenetexture, .usershortcut:
                return 52
            case .color, .bool:
                return 38
            }
        }
    }
}

/// Keeps a reused table row subscribed to value changes without requiring an
/// NSTableView reload. Only rows inside or near the viewport own one of these
/// observers, which bounds the SwiftUI work during continuous interactions.
private struct PropertyObservedRow: View {
    @ObservedObject var viewModel: WallpaperPropertiesViewModel
    let property: WEPropertyDescriptor
    let rowBuilder: (WEPropertyDescriptor) -> AnyView

    var body: some View {
        rowBuilder(property)
    }
}

private final class PropertyHostingCell: NSTableCellView {
    var hostingView: NSHostingView<AnyView>?
}
