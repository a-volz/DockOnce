import SwiftUI

struct ShareSidebar: NSViewRepresentable {
    struct Row: Equatable {
        let id: UUID
        let name: String
        let server: String
        let deviceName: String
        let symbol: String
        let connected: Bool
        var deviceModel: String? = nil
        var statusLabel: String = ""
    }

    let rows: [Row]
    let selection: UUID?
    let dragURL: (UUID) -> URL?
    let select: (UUID?) -> Void

    func makeCoordinator() -> DataSource { DataSource() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let tree = DeviceOutline()
        tree.headerView = nil
        tree.style = .inset
        tree.backgroundColor = .clear
        tree.indentationPerLevel = 16
        tree.allowsEmptySelection = true
        tree.allowsMultipleSelection = false
        tree.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
        tree.setDraggingSourceOperationMask([], forLocal: true)
        tree.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Share"))
        column.resizingMask = .autoresizingMask
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.dataSource = context.coordinator
        tree.delegate = context.coordinator
        scroll.documentView = tree
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tree = scroll.documentView as? NSOutlineView else { return }
        let source = context.coordinator
        source.dragURL = dragURL
        source.select = nil
        source.update(tree, rows: rows, selection: selection)
        source.select = select
    }

    private final class DeviceOutline: NSOutlineView {
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let index = row(at: point)
            if index < 0 {
                // A collapsed group may still have a logical selection with no visible row.
                window?.makeFirstResponder(self)
                (dataSource as? DataSource)?.clearSelection(in: self)
                return
            }
            guard let group = item(atRow: index) as? Group else {
                super.mouseDown(with: event)
                return
            }
            window?.makeFirstResponder(self)
            toggle(group)
        }

        func toggle(_ group: Group) {
            let expanding = !isItemExpanded(group)
            let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let outline = animated ? animator() : self
            if expanding {
                outline.expandItem(group)
            } else {
                outline.collapseItem(group)
            }
            guard animated, isItemExpanded(group) == expanding,
                let row = rowView(atRow: row(forItem: group), makeIfNecessary: false),
                let arrow = row.subviews.first(where: { $0.identifier == NSOutlineView.disclosureButtonIdentifier }),
                let layer = arrow.layer else { return }
            // AppKit animates the rows, but swaps the disclosure symbol immediately.
            // Rotate the newly displayed symbol from the previous angle around its center.
            let direction: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            let angle = (expanding ? -CGFloat.pi / 2 : CGFloat.pi / 2) * direction
            let x = layer.bounds.width * (0.5 - layer.anchorPoint.x)
            let y = layer.bounds.height * (0.5 - layer.anchorPoint.y)
            // AppKit owns the off-center anchor. Interpolating only the endpoints
            // moves the pivot along a chord, so recalculate the offset throughout.
            let turn = CAKeyframeAnimation(keyPath: "transform")
            let steps = 32
            turn.values = (0...steps).map { step in
                let rotation = angle * CGFloat(steps - step) / CGFloat(steps)
                let transform = CGAffineTransform(translationX: x, y: y)
                    .rotated(by: rotation)
                    .translatedBy(x: -x, y: -y)
                return NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
            }
            turn.duration = 0.18
            turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(turn, forKey: "disclosureTurn")
        }
    }

    final class Group: NSObject {
        let server: String
        var children = [Leaf]()
        init(_ server: String) { self.server = server }
    }
    final class Leaf: NSObject {
        var row: Row
        init(_ row: Row) { self.row = row }
    }

    @MainActor final class DataSource: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private var rows = [Row]()
        private(set) var groups = [Group]()
        private var selection: UUID?
        private var updating = false
        private var collapsing = false
        var dragURL: ((UUID) -> URL?)?
        var select: ((UUID?) -> Void)?

        func update(_ tree: NSOutlineView, rows: [Row], selection: UUID?) {
            updating = true
            defer { updating = false }
            let changed = self.selection != selection
            self.selection = selection
            if self.rows != rows {
                self.rows = rows
                let collapsed = Set(groups.filter { !tree.isItemExpanded($0) }.map(\.server))
                var byServer = [String: Group]()
                groups = []
                for row in rows {
                    let group = byServer[row.server] ?? Group(row.server)
                    if group.children.isEmpty {
                        byServer[row.server] = group
                        groups.append(group)
                    }
                    group.children.append(Leaf(row))
                }
                tree.reloadData()
                for group in groups where !collapsed.contains(group.server) { tree.expandItem(group) }
            }
            showSelection(tree, reveal: changed)
        }

        func clearSelection(in tree: NSOutlineView) {
            guard selection != nil else { return }
            selection = nil
            tree.deselectAll(nil)
            select?(nil)
        }

        private func showSelection(_ tree: NSOutlineView, reveal: Bool) {
            guard let selection else {
                if tree.selectedRow >= 0 { tree.deselectAll(nil) }
                return
            }
            for group in groups {
                guard let item = group.children.first(where: { $0.row.id == selection }) else { continue }
                if reveal && !tree.isItemExpanded(group) { tree.expandItem(group) }
                let index = tree.row(forItem: item)
                if index >= 0 && tree.selectedRow != index {
                    tree.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                    if reveal { tree.scrollRowToVisible(index) }
                } else if index < 0 && tree.selectedRow >= 0 {
                    tree.deselectAll(nil)
                }
                return
            }
        }

        func outlineView(_ tree: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            if item == nil { return groups.count }
            return (item as? Group)?.children.count ?? 0
        }

        func outlineView(_ tree: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            if let group = item as? Group { return group.children[index] }
            return groups[index]
        }

        func outlineView(_ tree: NSOutlineView, isItemExpandable item: Any) -> Bool { item is Group }
        func outlineView(_ tree: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Leaf }

        func outlineViewItemWillCollapse(_ notification: Notification) {
            collapsing = true
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            collapsing = false
            guard !updating, let tree = notification.object as? NSOutlineView else { return }
            showSelection(tree, reveal: false)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let tree = notification.object as? NSOutlineView else { return }
            showSelection(tree, reveal: false)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, !collapsing, let tree = notification.object as? NSOutlineView else { return }
            guard tree.selectedRow >= 0, let leaf = tree.item(atRow: tree.selectedRow) as? Leaf else {
                showSelection(tree, reveal: false)
                return
            }
            selection = leaf.row.id
            select?(leaf.row.id)
        }

        func outlineView(_ tree: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            guard let leaf = item as? Leaf, leaf.row.connected,
                let url = dragURL?(leaf.row.id), url.isFileURL else { return nil }
            return url as NSURL
        }

        func outlineView(_ tree: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            guard let leaf = item as? Leaf else { return 38 }
            let length = (leaf.row.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
            return length > tree.bounds.width - 112 ? 44 : 30
        }

        func outlineViewColumnDidResize(_ notification: Notification) {
            guard let tree = notification.object as? NSOutlineView, tree.numberOfRows > 0 else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                tree.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tree.numberOfRows))
            }
        }

        func outlineView(_ tree: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
            guard column != nil else { return nil }
            let group = item as? Group
            guard let row = (item as? Leaf)?.row ?? group?.children.first?.row else { return nil }
            let id = NSUserInterfaceItemIdentifier(group == nil ? "folder" : "device")
            let cell = tree.makeView(withIdentifier: id, owner: nil) as? Cell ?? Cell(header: group != nil)
            cell.identifier = id
            if let group {
                cell.name.stringValue = row.deviceName
                cell.picture.image = row.deviceModel.flatMap { Device.icon(for: $0) }
                    ?? NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
                cell.count.stringValue = String(group.children.count)
                cell.toolTip = group.server
            } else {
                cell.name.stringValue = row.name
                cell.name.setAccessibilityLabel(row.name + ", " + row.statusLabel)
                cell.picture.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                cell.status.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
                cell.status.contentTintColor = row.connected ? .systemGreen : .secondaryLabelColor
                cell.toolTip = row.connected ? String(localized: "In die Finder-Favoriten ziehen") : row.name
            }
            return cell
        }
    }

    private final class Cell: NSTableCellView {
        let name = NSTextField(wrappingLabelWithString: "")
        let picture = NSImageView()
        let status = NSImageView()
        let count = NSTextField(labelWithString: "")

        init(header: Bool) {
            super.init(frame: .zero)
            name.font = .systemFont(ofSize: 13, weight: header ? .semibold : .regular)
            name.maximumNumberOfLines = 2
            picture.setAccessibilityElement(false)
            status.setAccessibilityElement(false)
            name.cell?.truncatesLastVisibleLine = true
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            picture.imageScaling = .scaleProportionallyDown
            let side: CGFloat = header ? 30 : 17
            let trailing: NSView
            if header {
                let badge = NSView()
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 9
                badge.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
                count.setContentCompressionResistancePriority(.required, for: .horizontal)
                count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                count.alignment = .center
                count.textColor = .secondaryLabelColor
                count.translatesAutoresizingMaskIntoConstraints = false
                badge.addSubview(count)
                NSLayoutConstraint.activate([
                    badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 23),
                    badge.heightAnchor.constraint(equalToConstant: 18),
                    count.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -5),
                    count.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
                    count.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 5)
                ])
                trailing = badge
            } else {
                picture.contentTintColor = .controlAccentColor
                status.widthAnchor.constraint(equalToConstant: 23).isActive = true
                trailing = status
            }
            for view in [picture, name, trailing] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
                view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                picture.widthAnchor.constraint(equalToConstant: side),
                picture.heightAnchor.constraint(equalToConstant: side),
                name.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 7),
                name.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -6),
                trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
            ])
        }

        required init?(coder: NSCoder) { nil }
    }
}
