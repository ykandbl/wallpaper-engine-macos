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

    @State private var section: String?
    @State private var search = ""
    @State private var searching = false

    private var groups: [WEPropertyDescriptor] {
        viewModel.visibleProperties.filter { $0.type == .group }
    }

    private var currentSection: String? {
        if let section, section.isEmpty || groups.contains(where: { $0.id == section }) { return section }
        // Large projects often start with credits and help. Open the first
        // adjustable section without discarding that preamble or its controls.
        return groups.count >= 3 ? groups.first?.id : nil
    }

    private var rows: [WEPropertyDescriptor] {
        let visible = viewModel.visibleProperties
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return visible.filter { item in
                item.type != .group && (item.text.localizedCaseInsensitiveContains(query)
                    || item.comboOptions?.contains { $0.label.localizedCaseInsensitiveContains(query) } == true)
            }
        }
        guard let currentSection, !currentSection.isEmpty,
              let start = visible.firstIndex(where: { $0.id == currentSection }) else { return visible }
        return Array(visible.dropFirst(start + 1).prefix { $0.type != .group })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !viewModel.hasProperties {
                emptyState
            } else {
                if !groups.isEmpty || viewModel.properties.count > 15 {
                    HStack(spacing: 8) {
                        if searching {
                            TextField("Search…", text: $search)
                                .textFieldStyle(.roundedBorder)
                                .onExitCommand { searching = false; search = "" }
                        } else if !groups.isEmpty {
                            Picker("General", selection: Binding(
                                get: { currentSection ?? "" }, set: { section = $0 }
                            )) {
                                Text("All").tag("")
                                Divider()
                                ForEach(groups) { Text(verbatim: $0.text).tag($0.id) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        } else { Spacer() }
                        Button {
                            searching.toggle()
                            search = ""
                        } label: {
                            Image(systemName: searching ? "xmark.circle.fill" : "magnifyingglass")
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .help(searching ? Text("Clear Search") : Text("Search"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    Divider()
                }

                PropertyTableView(viewModel: viewModel, rows: rows) { prop in
                    AnyView(
                        propertyControl(for: prop)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    )
                }
                .id(currentSection)
                .padding(.horizontal, 6)
                .overlay {
                    if rows.isEmpty && !search.isEmpty {
                        Button("Clear Search") { search = "" }.buttonStyle(.link)
                    }
                }

                Divider()
                HStack {
                    Spacer()
                    Button("恢复默认值") { viewModel.resetToDefaults() }
                        .controlSize(.small)
                }
                .padding(8)
            }
        }
        .frame(minWidth: 280, minHeight: 200)
        .onChange(of: viewModel.properties) { _ in
            section = nil
            search = ""
            searching = false
        }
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
        case .slider, .bool, .combo, .color, .text, .group:
            EmptyView() // Native controls in PropertyControlCell.
        case .textinput:
            textInput(for: prop)
        case .scenetexture:
            sceneTextureControl(for: prop)
        case .usershortcut:
            userShortcutControl(for: prop)
        }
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

    private func stringValue(for key: String) -> String {
        if case .string(let v) = viewModel.currentValues[key] { return v }
        if case .int(let v) = viewModel.currentValues[key] { return String(v) }
        return ""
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

/// Text editing and file/shortcut pickers keep their SwiftUI bindings.
/// Repeated lightweight rows are native, not rebuilt as hosting trees.
private struct PropertyTableView: NSViewRepresentable {
    @ObservedObject var viewModel: WallpaperPropertiesViewModel
    let rows: [WEPropertyDescriptor]
    let rowBuilder: (WEPropertyDescriptor) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, rows: rows, rowBuilder: rowBuilder)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = NSTableView()
        tableView.usesAutomaticRowHeights = false
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 3)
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
            coordinator.visibleProperties != rows
        coordinator.viewModel = viewModel
        coordinator.rowBuilder = rowBuilder

        // `currentValues` is published for every control update, including
        // every tick of a slider drag. Reloading the table here tears down the
        // active tracking view and reconstructs every visible SwiftUI host.
        // The hosted rows observe the model directly, so a reload is only
        // necessary when the model identity or row structure changes.
        if modelChanged || visiblePropertiesChanged {
            coordinator.visibleProperties = rows
            tableView.reloadData()
        } else {
            let rows = tableView.rows(in: tableView.visibleRect)
            guard rows.location != NSNotFound else { return }
            for i in rows.location..<NSMaxRange(rows) {
                (tableView.view(atColumn: 0, row: i, makeIfNecessary: false) as? PropertyControlCell)?.refresh()
            }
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
            rows: [WEPropertyDescriptor],
            rowBuilder: @escaping (WEPropertyDescriptor) -> AnyView
        ) {
            self.viewModel = viewModel
            self.rowBuilder = rowBuilder
            self.visibleProperties = rows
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

            let property = visibleProperties[row]
            let identifier = NSUserInterfaceItemIdentifier("property-" + property.type.rawValue)
            switch property.type {
            case .slider, .bool, .combo, .color, .group, .text:
                let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? PropertyControlCell
                    ?? PropertyControlCell(type: property.type)
                cell.identifier = identifier
                cell.bind(property, to: viewModel)
                return cell
            case .textinput, .scenetexture, .usershortcut: break
            }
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
                hostingView.sizingOptions = []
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

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            (rowView.view(atColumn: 0) as? PropertyControlCell)?.refresh()
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let tableView, tableView.numberOfRows > 0 else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
            }
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard visibleProperties.indices.contains(row) else {
                return 42
            }
            let property = visibleProperties[row]
            let width = max(120, (tableView.tableColumns.first?.width ?? 260) - 16)
            let reserved: CGFloat = property.type == .bool ? 32 : (property.type == .color ? 52 : 0)
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let height = ceil((property.text as NSString).boundingRect(
                with: NSSize(width: width - reserved, height: 1600),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            ).height)
            switch property.type {
            case .group: return max(34, height + 14)
            case .text: return max(26, height + 10)
            case .slider, .combo: return max(51, height + 35)
            case .textinput, .scenetexture, .usershortcut: return max(55, height + 34)
            case .color, .bool: return max(32, height + 10)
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

/// Each type has its own reuse queue. Scrolling rebinds existing controls; only
/// explicit target/action events can mutate the model or push to the renderer.
private final class PropertyControlCell: NSTableCellView {
    private weak var model: WallpaperPropertiesViewModel?
    private var item: WEPropertyDescriptor?
    private let caption = NSTextField(labelWithString: "")
    private var slider: PropertySlider?
    private var readout: NSTextField?
    private var toggle: NSSwitch?
    private var choices: NSPopUpButton?
    private var well: NSColorWell?
    private var lastValue: WEPropertyValue?

    init(type: WEPropertyType) {
        super.init(frame: .zero)
        caption.font = .systemFont(ofSize: NSFont.systemFontSize)
        caption.textColor = .labelColor
        caption.maximumNumberOfLines = 0
        caption.lineBreakMode = .byWordWrapping
        caption.cell?.wraps = true
        addSubview(caption)
        switch type {
        case .bool:
            let b = NSSwitch()
            b.controlSize = .small
            b.target = self
            b.action = #selector(change)
            toggle = b
            addSubview(b)
        case .slider:
            let s = PropertySlider()
            s.target = self
            s.action = #selector(change)
            s.isContinuous = true
            slider = s
            addSubview(s)
            let number = NSTextField(labelWithString: "")
            number.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            number.alignment = .right
            readout = number
            addSubview(number)
        case .combo:
            let b = NSPopUpButton(frame: .zero, pullsDown: false)
            b.target = self
            b.action = #selector(change)
            choices = b
            addSubview(b)
        case .color:
            let w = NSColorWell()
            w.target = self
            w.action = #selector(change)
            well = w
            addSubview(w)
        case .text:
            caption.textColor = .secondaryLabelColor
            caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            caption.isSelectable = true
        case .group:
            caption.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            caption.textColor = .controlAccentColor
            wantsLayer = true
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
            layer?.cornerRadius = 6
        default: break
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let w = max(0, bounds.width - 12)
        let h = bounds.height
        let stacked = slider != nil || choices != nil
        let inset: CGFloat = toggle != nil ? 36 : (well != nil ? 48 : 0)
        let labelWidth = max(0, w - inset)
        let natural = caption.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 1600)).height ?? 18
        let labelHeight = stacked ? max(0, h - 32) : min(h, ceil(natural) + 1)
        let labelY = stacked ? (isFlipped ? 3 : h - labelHeight - 3) : (h - labelHeight) / 2
        caption.frame = NSRect(x: 6, y: labelY, width: labelWidth, height: labelHeight)
        toggle?.frame = NSRect(x: w - 24, y: (h - 20) / 2, width: 30, height: 20)
        well?.frame = NSRect(x: w - 34, y: (h - 24) / 2, width: 40, height: 24)
        let y = isFlipped ? h - 28 : 2
        slider?.frame = NSRect(x: 6, y: y, width: max(0, w - 65), height: 24)
        readout?.frame = NSRect(x: max(0, w - 54), y: y + 3, width: 60, height: 18)
        choices?.frame = NSRect(x: 4, y: y, width: w + 4, height: 26)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        well?.deactivate()
        model = nil
        item = nil
        lastValue = nil
    }

    func bind(_ property: WEPropertyDescriptor, to model: WallpaperPropertiesViewModel) {
        if item?.id != property.id { well?.deactivate() }
        self.model = model
        item = property
        lastValue = nil
        caption.stringValue = property.text
        toolTip = property.text
        toggle?.setAccessibilityLabel(property.text)
        slider?.minValue = property.sliderMin ?? 0
        slider?.maxValue = max(property.sliderMin ?? 0, property.sliderMax ?? 1)
        slider?.setAccessibilityLabel(property.text)
        well?.setAccessibilityLabel(property.text)
        if let choices {
            choices.setAccessibilityLabel(property.text)
            choices.removeAllItems()
            for option in property.comboOptions ?? [] {
                choices.menu?.addItem(NSMenuItem(title: option.label, action: nil, keyEquivalent: ""))
            }
        }
        refresh()
        needsLayout = true
    }

    func refresh() {
        guard let item, let model else { return }
        let value = model.currentValues[item.id] ?? item.defaultValue
        guard value != lastValue else { return }
        lastValue = value
        switch value {
        case .bool(let v): toggle?.state = v ? .on : .off
        case .float(let v):
            slider?.doubleValue = v
            readout?.stringValue = String(format: "%.*f", min(8, max(0, item.sliderPrecision ?? 2)), v)
        case .color(let r, let g, let b):
            let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            if well?.color != c { well?.color = c }
        case .string(let v): select(v)
        case .int(let v): select(String(v))
        default: break
        }
    }

    private func select(_ value: String) {
        choices?.selectItem(at: item?.comboOptions?.firstIndex { $0.value == value } ?? -1)
    }

    @objc private func change() {
        guard let item, let model else { return }
        let next: WEPropertyValue
        if let slider { next = .float(slider.doubleValue) }
        else if let toggle { next = .bool(toggle.state == .on) }
        else if let choices, let options = item.comboOptions, options.indices.contains(choices.indexOfSelectedItem) {
            next = .string(options[choices.indexOfSelectedItem].value)
        } else if let c = well?.color.usingColorSpace(.sRGB) {
            next = .color(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
        } else { return }
        model.setValue(next, forKey: item.id)
        // Read the clamped, stepped value even for a drag within one step.
        if slider != nil { lastValue = nil }
        refresh()
    }
}

private final class PropertySlider: NSSlider {
    override func scrollWheel(with event: NSEvent) {
        // A wheel gesture over a value is a scroll, not an edit.
        nextResponder?.scrollWheel(with: event)
    }
}
