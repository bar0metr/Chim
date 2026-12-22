import AppKit
import SwiftUI

/// Immutable input for the native outline. Built inside a SwiftUI body so
/// Observation tracks every model property the outline displays.
struct SidebarSnapshot: Equatable {
    var contents: [ReaderNode]
    var indexEntries: [ReaderIndexEntry]
    var isIndexVisible: Bool
    var selectedNodeID: String?
    var expandedNodeIDs: Set<String>
    var language: AppLanguage
    var restoreToken: Int
    var restoreOffset: Double

    @MainActor
    init(model: ReaderDocumentModel, coordinator: ReaderWindowCoordinator) {
        self.contents = model.contents
        self.indexEntries = model.indexEntries
        self.isIndexVisible = model.isIndexVisible
        self.selectedNodeID = model.selectedNodeID
        self.expandedNodeIDs = model.expandedNodeIDs
        self.language = L10n.language
        self.restoreToken = coordinator.outlineRestoreToken
        self.restoreOffset = coordinator.outlineRestoreOffset
    }
}

/// Reference-type row item. Equality is the stable node ID, so AppKit's
/// expanded-item bookkeeping survives rebuilt generations and label changes.
final class SidebarItem: NSObject {
    enum Kind: Equatable {
        case section
        case contentsGroup
        case contentsTopic
        case indexEntry
    }

    let id: String
    let title: String
    let secondary: String?
    let target: String?
    let kind: Kind
    /// Stable model ID of the contents node or index entry.
    let modelID: String?
    let indexEntry: ReaderIndexEntry?
    var children: [SidebarItem]

    init(
        id: String,
        title: String,
        secondary: String? = nil,
        target: String? = nil,
        kind: Kind,
        modelID: String? = nil,
        indexEntry: ReaderIndexEntry? = nil,
        children: [SidebarItem] = []
    ) {
        self.id = id
        self.title = title
        self.secondary = secondary
        self.target = target
        self.kind = kind
        self.modelID = modelID
        self.indexEntry = indexEntry
        self.children = children
    }

    override var hash: Int { id.hashValue }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? SidebarItem else { return false }
        return other.id == id
    }

    /// Self and every descendant, depth first.
    var flattened: [SidebarItem] {
        [self] + children.flatMap(\.flattened)
    }
}

/// `NSOutlineView` wrapped for SwiftUI: native disclosure triangles, keyboard
/// selection, accessibility and source-list styling.
struct SidebarOutlineRepresentable: NSViewRepresentable {
    let snapshot: SidebarSnapshot
    let coordinator: ReaderWindowCoordinator

    func makeCoordinator() -> OutlineController {
        OutlineController(coordinator: coordinator)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let outlineView = NSOutlineView()
        outlineView.style = .sourceList
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.allowsColumnReordering = false
        outlineView.allowsColumnResizing = true
        outlineView.allowsColumnSelection = false
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.rowHeight = 24
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.indentationPerLevel = 14
        outlineView.autosaveExpandedItems = false
        outlineView.autosaveTableColumns = false
        outlineView.usesAutomaticRowHeights = false
        outlineView.focusRingType = .default
        outlineView.backgroundColor = .clear
        outlineView.headerView = nil
        outlineView.gridStyleMask = []
        outlineView.floatsGroupRows = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarColumn"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 100
        column.width = 240
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        outlineView.setAccessibilityIdentifier("sidebar.outline")

        scrollView.documentView = outlineView
        context.coordinator.attach(outlineView: outlineView, scrollView: scrollView)
        context.coordinator.apply(snapshot: snapshot, initial: true)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.coordinator = coordinator
        context.coordinator.apply(snapshot: snapshot, initial: false)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: OutlineController) {
        coordinator.cleanup()
    }
}

/// Data source, delegate and state restoration for one outline view.
@MainActor
final class OutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var coordinator: ReaderWindowCoordinator
    private weak var outlineView: NSOutlineView?
    private weak var scrollView: NSScrollView?

    private var appliedSnapshot: SidebarSnapshot?
    private var appliedLanguage: AppLanguage?
    private var roots: [SidebarItem] = []
    private var itemsByID: [String: SidebarItem] = [:]
    private var isSyncing = false
    private var lastSelectedItemID: String?
    private var lastRestoreToken: Int?
    private var restoreGeneration = 0
    private var boundsObserver: NSObjectProtocol?
    private var hasAppliedOnce = false

    init(coordinator: ReaderWindowCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func attach(outlineView: NSOutlineView, scrollView: NSScrollView) {
        self.outlineView = outlineView
        self.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reportScrollOffset()
            }
        }
    }

    func cleanup() {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        restoreGeneration += 1
    }

    // MARK: Snapshot application

    func apply(snapshot: SidebarSnapshot, initial: Bool) {
        guard let outlineView else { return }
        let languageChanged = appliedLanguage != snapshot.language
        if hasAppliedOnce, !languageChanged, appliedSnapshot == snapshot {
            return
        }
        let previousSelected = appliedSnapshot?.selectedNodeID
        appliedSnapshot = snapshot
        appliedLanguage = snapshot.language
        hasAppliedOnce = true

        outlineView.setAccessibilityLabel(L10n.string("Contents & Index"))
        outlineView.menu = nil

        isSyncing = true
        rebuildTree(snapshot)
        outlineView.reloadData()
        applyExpansion(snapshot)
        syncSelection(snapshot, previousSelected: previousSelected)
        isSyncing = false

        if lastRestoreToken != snapshot.restoreToken {
            lastRestoreToken = snapshot.restoreToken
            scheduleRestoreScroll(offset: snapshot.restoreOffset)
        } else if initial {
            scheduleRestoreScroll(offset: 0)
        }
    }

    private func rebuildTree(_ snapshot: SidebarSnapshot) {
        var roots: [SidebarItem] = []
        let contentsChildren = snapshot.contents.map { makeContentsItem($0) }
        roots.append(SidebarItem(
            id: "section:contents",
            title: L10n.string("Contents"),
            kind: .section,
            children: contentsChildren))

        if snapshot.isIndexVisible, !snapshot.indexEntries.isEmpty {
            let children = snapshot.indexEntries.map { entry -> SidebarItem in
                let title = entry.keyword.isEmpty ? entry.target : entry.keyword
                let secondary = entry.title.flatMap { value -> String? in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != title else { return nil }
                    return trimmed
                }
                return SidebarItem(
                    id: "index:" + entry.id,
                    title: title,
                    secondary: secondary,
                    target: entry.target,
                    kind: .indexEntry,
                    modelID: entry.id,
                    indexEntry: entry)
            }
            roots.append(SidebarItem(
                id: "section:index",
                title: L10n.string("Index"),
                kind: .section,
                children: children))
        }

        self.roots = roots
        var map: [String: SidebarItem] = [:]
        for root in roots {
            for item in root.flattened {
                map[item.id] = item
            }
        }
        itemsByID = map
    }

    private func makeContentsItem(_ node: ReaderNode) -> SidebarItem {
        let title = node.title.isEmpty ? (node.target ?? "—") : node.title
        return SidebarItem(
            id: "contents:" + node.id,
            title: title,
            secondary: nil,
            target: node.target,
            kind: node.isGroup ? .contentsGroup : .contentsTopic,
            modelID: node.id,
            children: node.children.map { makeContentsItem($0) })
    }

    private func applyExpansion(_ snapshot: SidebarSnapshot) {
        guard let outlineView else { return }
        for root in roots {
            if root.children.isEmpty { continue }
            if !outlineView.isItemExpanded(root) {
                outlineView.expandItem(root)
            }
            if root.kind == .section { continue }
        }
        // Expand contents nodes exactly as the model records them. Sections
        // stay open; they are not part of the model's expanded-ID set.
        for root in roots where root.kind == .section {
            for item in root.flattened.dropFirst() {
                expandIfNeeded(item, snapshot: snapshot, outlineView: outlineView)
            }
        }
    }

    private func expandIfNeeded(_ item: SidebarItem, snapshot: SidebarSnapshot, outlineView: NSOutlineView) {
        guard !item.children.isEmpty else { return }
        guard let modelID = item.modelID else { return }
        let shouldExpand = snapshot.expandedNodeIDs.contains(modelID)
        let isExpanded = outlineView.isItemExpanded(item)
        if shouldExpand, !isExpanded {
            outlineView.expandItem(item)
        } else if !shouldExpand, isExpanded {
            outlineView.collapseItem(item)
        }
        // Children of a collapsed item are not realized, so recursion is only
        // needed for rows AppKit currently knows about; expanding the parent
        // first makes the child items visible to row(forItem:).
        if shouldExpand {
            for child in item.children {
                expandIfNeeded(child, snapshot: snapshot, outlineView: outlineView)
            }
        }
    }

    private func syncSelection(_ snapshot: SidebarSnapshot, previousSelected: String?) {
        guard let outlineView else { return }
        let targetItem: SidebarItem?
        if let selectedNodeID = snapshot.selectedNodeID {
            targetItem = itemsByID["contents:" + selectedNodeID]
        } else {
            targetItem = nil
        }
        guard let item = targetItem else {
            lastSelectedItemID = nil
            if outlineView.selectedRow >= 0 {
                outlineView.deselectAll(nil)
            }
            return
        }
        let row = outlineView.row(forItem: item)
        guard row >= 0 else {
            lastSelectedItemID = nil
            if outlineView.selectedRow >= 0 {
                outlineView.deselectAll(nil)
            }
            return
        }
        if outlineView.selectedRow != row || outlineView.selectedRowIndexes.count != 1 {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if lastSelectedItemID != item.id || previousSelected != snapshot.selectedNodeID {
            outlineView.scrollRowToVisible(row)
        }
        lastSelectedItemID = item.id
    }

    // MARK: Scroll

    private func scheduleRestoreScroll(offset: Double) {
        restoreGeneration += 1
        let generation = restoreGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.restoreGeneration == generation else { return }
            self.performRestoreScroll(offset: offset)
            self.reportScrollOffset()
        }
    }

    private func performRestoreScroll(offset: Double) {
        guard let outlineView, let scrollView else { return }
        outlineView.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let contentHeight = outlineView.frame.height
        let visibleHeight = clipView.bounds.height
        let maximum = max(0, contentHeight - visibleHeight)
        let desired = min(max(0, CGFloat(offset)), maximum)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: desired))
        scrollView.reflectScrolledClipView(clipView)
    }

    func reportScrollOffset() {
        guard let scrollView else { return }
        let offset = max(0, Double(scrollView.contentView.bounds.origin.y))
        coordinator.reportOutlineScrollOffset(offset)
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? SidebarItem else { return roots.count }
        return item.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? SidebarItem else { return roots[index] }
        return item.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? SidebarItem else { return false }
        return !item.children.isEmpty
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarItem)?.kind == .section
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let item = item as? SidebarItem else { return false }
        switch item.kind {
        case .section:
            return false
        case .contentsGroup:
            // Clicking a group row toggles its expansion and never opens a
            // topic or changes the selected row.
            if !isSyncing, let modelID = item.modelID {
                coordinator.openContentsNode(modelID)
            }
            return false
        case .contentsTopic, .indexEntry:
            return true
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing, let outlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let item = outlineView.item(atRow: row) as? SidebarItem else { return }
        switch item.kind {
        case .contentsTopic:
            if let modelID = item.modelID {
                coordinator.openContentsNode(modelID)
            }
        case .indexEntry:
            if let entry = item.indexEntry {
                coordinator.openIndexEntry(entry)
            }
        case .section, .contentsGroup:
            break
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isSyncing else { return }
        guard let item = notification.userInfo?["NSObject"] as? SidebarItem else { return }
        guard item.kind != .section, let modelID = item.modelID else { return }
        coordinator.setNodeExpanded(modelID, true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isSyncing else { return }
        guard let item = notification.userInfo?["NSObject"] as? SidebarItem else { return }
        guard item.kind != .section, let modelID = item.modelID else { return }
        coordinator.setNodeExpanded(modelID, false)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? SidebarItem else { return nil }
        let identifier = SidebarCellView.identifier
        let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarCellView)
            ?? SidebarCellView()
        cell.identifier = identifier
        cell.configure(item)
        return cell
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        toolTipFor cell: NSCell,
        rect: NSRectPointer,
        tableColumn: NSTableColumn?,
        item: Any,
        mouseLocation: NSPoint
    ) -> String {
        guard let item = item as? SidebarItem else { return "" }
        switch item.kind {
        case .section:
            return ""
        case .indexEntry:
            return item.secondary.map { "\(item.title) — \($0)" } ?? item.title
        case .contentsGroup, .contentsTopic:
            return item.title
        }
    }
}

/// Reusable two-part row: title plus optional secondary detail (index target).
final class SidebarCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCellView")

    private let titleLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        secondaryLabel.translatesAutoresizingMaskIntoConstraints = false
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.cell?.truncatesLastVisibleLine = true
        secondaryLabel.textColor = .secondaryLabelColor
        secondaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        secondaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        addSubview(titleLabel)
        addSubview(secondaryLabel)
        self.textField = titleLabel

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            secondaryLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            secondaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            secondaryLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            secondaryLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
        ])
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ item: SidebarItem) {
        switch item.kind {
        case .section:
            titleLabel.stringValue = item.title
            titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            titleLabel.textColor = .secondaryLabelColor
            secondaryLabel.stringValue = ""
            secondaryLabel.isHidden = true
            toolTip = nil
        case .contentsGroup, .contentsTopic:
            titleLabel.stringValue = item.title
            titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            titleLabel.textColor = .labelColor
            secondaryLabel.stringValue = ""
            secondaryLabel.isHidden = true
            toolTip = item.title
        case .indexEntry:
            titleLabel.stringValue = item.title
            titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            titleLabel.textColor = .labelColor
            if let secondary = item.secondary {
                secondaryLabel.stringValue = secondary
                secondaryLabel.isHidden = false
                secondaryLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
            } else {
                secondaryLabel.stringValue = ""
                secondaryLabel.isHidden = true
            }
            toolTip = item.secondary ?? item.target
        }
        setAccessibilityLabel(item.title)
    }
}
