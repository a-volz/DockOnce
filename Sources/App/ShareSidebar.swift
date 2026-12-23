import SwiftUI

// NSTableView keeps the native highlight, keyboard selection and accessibility
// selection in sync even when the user clicks below the last row.
struct ShareSidebar: NSViewRepresentable {
    struct Row: Equatable {
        let id: UUID
        let name: String
        let host: String
        let symbol: String
        let connected: Bool
        var deviceModel: String? = nil
    }

    let rows: [Row]
    let selection: UUID?
    let dragURL: (UUID) -> URL?
    let select: (UUID) -> Void

    func makeCoordinator() -> DataSource { DataSource() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let table = NSTableView()
        table.headerView = nil
        table.style = .sourceList
        table.backgroundColor = .clear
        table.rowHeight = 45
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Share"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let source = context.coordinator
        source.dragURL = dragURL
        source.select = nil
        defer { source.select = select }
        if source.rows != rows {
            source.rows = rows
            table.reloadData()
        }
        if let index = rows.firstIndex(where: { $0.id == selection }), table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
    }

    @MainActor final class DataSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [Row] = []
        var dragURL: ((UUID) -> URL?)?
        var select: ((UUID) -> Void)?

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row), rows[row].connected,
                let url = dragURL?(rows[row].id), url.isFileURL
            else { return nil }
            return url as NSURL
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table = notification.object as? NSTableView,
                rows.indices.contains(table.selectedRow)
            else { return }
            select?(rows[table.selectedRow].id)
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, rows.indices.contains(row) else { return nil }
            let cell =
                tableView.makeView(withIdentifier: column.identifier, owner: nil) as? Cell
                ?? Cell(frame: .zero)
            cell.identifier = column.identifier
            let item = rows[row]
            cell.toolTip = item.connected ? String(localized: "In die Finder-Favoriten ziehen") : nil
            cell.name.stringValue = item.name
            cell.host.stringValue = item.host
            cell.device.image = item.deviceModel.flatMap { Device.icon(for: $0) }
            cell.device.isHidden = cell.device.image == nil
            cell.icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            cell.icon.contentTintColor = item.connected ? .systemGreen : .secondaryLabelColor
            return cell
        }
    }

    private final class Cell: NSTableCellView {
        let name = NSTextField(labelWithString: "")
        let host = NSTextField(labelWithString: "")
        let icon = NSImageView()
        let device = NSImageView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            host.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            host.textColor = .secondaryLabelColor
            for field in [name, host] {
                field.lineBreakMode = .byTruncatingTail
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let labels = NSStackView(views: [name, host])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 2
            device.imageScaling = .scaleProportionallyDown
            let content = NSStackView(views: [device, labels])
            content.addView(icon, in: .trailing)
            content.spacing = 6
            content.translatesAutoresizingMaskIntoConstraints = false
            addSubview(content)
            NSLayoutConstraint.activate([
                device.widthAnchor.constraint(equalToConstant: 28),
                device.heightAnchor.constraint(equalToConstant: 28),
                icon.widthAnchor.constraint(equalToConstant: 16),
                content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                content.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        override var backgroundStyle: NSView.BackgroundStyle {
            didSet {
                name.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
                host.textColor =
                    backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
            }
        }
    }
}
