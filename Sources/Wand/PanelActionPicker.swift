//
//  PanelActionPicker.swift
//  Wand
//
//  The searchable action picker popover (design v23 ②)
//

import AppKit
import WandCore

extension RemoteAction {
    /// What the action is for ("Submit input"), shown under its title and searched.
    var useText: String {
        let key = "use.\(rawValue)"
        let text = tr(key)
        return text == key ? "" : text
    }

    /// Extra search words (comma-separated in the strings file).
    var searchAliases: [String] {
        let key = "alias.\(rawValue)"
        let text = tr(key)
        return text == key ? [] : text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var catalogText: ActionCatalog.Text {
        ActionCatalog.Text(title: displayTitle, use: useText, aliases: searchAliases + [rawValue])
    }
}

extension ActionCatalog.Category {
    var title: String { tr("picker.category.\(rawValue)") }
}

/// 420 × 540 popover: a header naming the target, a search field, then either categories and
/// their actions (browsing) or grouped results (searching). Typing filters; ↑↓ move without
/// leaving the field; Return picks; Esc clears the search, then closes; ⌘1–8 jump to a category.
final class ActionPickerController: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case header(ActionCatalog.Category)
        case action(RemoteAction)
    }

    private let targetTitle: String
    private let current: RemoteAction
    private let onPick: (RemoteAction) -> Void
    /// Height from `PickerPlacement` (360…540); only the action list scrolls when it is short.
    private let height: CGFloat
    private let search = NSSearchField()
    private let categories = NSTableView()
    private let actions = NSTableView()
    private var category: ActionCatalog.Category = .common
    private var rows: [Row] = []
    private var isSearching = false

    init(targetTitle: String, current: RemoteAction, height: CGFloat = PickerPlacement.maximumHeight,
         onPick: @escaping (RemoteAction) -> Void) {
        self.targetTitle = targetTitle
        self.current = current
        self.onPick = onPick
        self.height = height
        super.init(nibName: nil, bundle: nil)
        if let home = ActionCatalog.Category.allCases.first(where: { $0 != .common && ActionCatalog.actions(in: $0).contains(current) }),
           !ActionCatalog.actions(in: .common).contains(current) {
            category = home
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let root = PickerRootView(frame: NSRect(x: 0, y: 0, width: 420, height: height))
        root.onCategoryShortcut = { [weak self] index in self?.jump(toCategory: index) }

        let header = NSTextField(labelWithAttributedString: {
            let s = NSMutableAttributedString(string: tr("picker.for.prefix"), attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: WandColors.secondaryText])
            s.append(NSAttributedString(string: targetTitle, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            s.append(NSAttributedString(string: tr("picker.for.suffix"), attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: WandColors.secondaryText]))
            return s
        }())
        header.lineBreakMode = .byTruncatingTail

        search.placeholderString = tr("picker.search")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel(tr("picker.search.a11y"))

        configure(categories, rowHeight: 26, label: tr("picker.categories.a11y"))
        configure(actions, rowHeight: 38, label: tr("picker.actions.a11y"))
        categories.target = self
        categories.action = #selector(categoryClicked)
        actions.target = self
        actions.action = #selector(actionClicked)

        let catScroll = scroll(categories)
        let actScroll = scroll(actions)
        let topSep = HairlineView(), midSep = HairlineView(), footSep = HairlineView()
        let footer = NSTextField(labelWithString: tr("picker.footer"))
        footer.font = .systemFont(ofSize: 10.5)
        footer.textColor = WandColors.secondaryText

        for v in [header, search, topSep, catScroll, midSep, actScroll, footSep, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        catScrollView = catScroll
        midSeparator = midSep
        let catWidth = catScroll.widthAnchor.constraint(equalToConstant: 136)
        categoryWidth = catWidth
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 420),
            root.heightAnchor.constraint(equalToConstant: height),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            search.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            topSep.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            topSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topSep.heightAnchor.constraint(equalToConstant: 1),
            footSep.heightAnchor.constraint(equalToConstant: 1),
            catScroll.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            catScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            catWidth,
            catScroll.bottomAnchor.constraint(equalTo: footSep.topAnchor),
            midSep.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            midSep.bottomAnchor.constraint(equalTo: footSep.topAnchor),
            midSep.leadingAnchor.constraint(equalTo: catScroll.trailingAnchor),
            midSep.widthAnchor.constraint(equalToConstant: 1),
            actScroll.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            actScroll.leadingAnchor.constraint(equalTo: midSep.trailingAnchor),
            actScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actScroll.bottomAnchor.constraint(equalTo: footSep.topAnchor),
            footSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footSep.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        // The required 420 × 540 above sizes the popover (preferredContentSize would replace
        // them with priority-501 constraints that the tables can squeeze).
        view = root
        reloadRows()
    }

    private var catScrollView: NSScrollView?
    private var midSeparator: NSView?
    private var categoryWidth: NSLayoutConstraint?

    private var arrowMonitor: Any?

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
        scrollToSelection()
        // ↑↓ always move in the action list while the picker is open, whatever has focus and
        // whatever flags the event carries (real arrow keys add .numericPad / .function;
        // synthesized ones may not, and then the field editor never reports moveUp / moveDown).
        if arrowMonitor == nil {
            arrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self, event.window === self.view.window else { return event }
                return self.handleArrow(event) ? nil : event
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let monitor = arrowMonitor { NSEvent.removeMonitor(monitor) }
        arrowMonitor = nil
    }

    /// Down / up arrow (key codes 125 / 126) without ⌘⌥⌃: move the action highlight.
    func handleArrow(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 125: moveSelection(by: 1); return true
        case 126: moveSelection(by: -1); return true
        default: return false
        }
    }

    /// The highlighted action (for tests and the renderer harness).
    var highlightedAction: RemoteAction? {
        let row = actions.selectedRow
        guard rows.indices.contains(row), case .action(let action) = rows[row] else { return nil }
        return action
    }

    /// F2: scroll only once the list has its real height. Scrolling at load time (zero height)
    /// left the rows above the selected one out of view ("Common" showed only "None").
    private func scrollToSelection() {
        view.layoutSubtreeIfNeeded()
        actions.enclosingScrollView?.contentView.scroll(to: .zero)
        if actions.selectedRow >= 0 { actions.scrollRowToVisible(actions.selectedRow) }
        actions.enclosingScrollView?.reflectScrolledClipView(actions.enclosingScrollView!.contentView)
    }

    private func configure(_ table: NSTableView, rowHeight: CGFloat, label: String) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(label)
        if #available(macOS 11.0, *) { table.style = .plain }
    }

    private func scroll(_ table: NSTableView) -> NSScrollView {
        let s = NSScrollView()
        s.documentView = table
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.borderType = .noBorder
        return s
    }

    private func reloadRows() {
        let query = search.stringValue
        isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        catScrollView?.isHidden = isSearching
        midSeparator?.isHidden = isSearching
        categoryWidth?.constant = isSearching ? 0 : 136
        if isSearching {
            rows = ActionCatalog.search(query) { $0.catalogText }.flatMap { [Row.header($0.category)] + $0.actions.map(Row.action) }
        } else {
            rows = ActionCatalog.actions(in: category).map(Row.action)
        }
        categories.reloadData()
        if let index = ActionCatalog.Category.allCases.firstIndex(of: category) {
            categories.selectRowIndexes([index], byExtendingSelection: false)
        }
        actions.reloadData()
        let selected = rows.firstIndex { if case .action(let a) = $0 { return isSearching || a == current } else { return false } }
            ?? rows.firstIndex { if case .action = $0 { return true } else { return false } }
        if let row = selected { actions.selectRowIndexes([row], byExtendingSelection: false) }
        if view.window != nil { scrollToSelection() }
    }

    private func jump(toCategory index: Int) {
        let all = ActionCatalog.Category.allCases
        guard all.indices.contains(index) else { return }
        search.stringValue = ""
        category = all[index]
        reloadRows()
        view.window?.makeFirstResponder(search)
    }

    /// F3: a click picks the category and hands the keyboard back to the search field, where
    /// ↑↓ move in the action list (as the footer says).
    @objc private func categoryClicked() {
        selectCategory(categories.clickedRow >= 0 ? categories.clickedRow : categories.selectedRow)
        view.window?.makeFirstResponder(search)
    }

    func selectCategory(_ row: Int) {
        let all = ActionCatalog.Category.allCases
        guard all.indices.contains(row), all[row] != category || isSearching else { return }
        search.stringValue = ""
        category = all[row]
        reloadRows()
    }

    /// The category table's selection (however it changed: click, arrow keys, VoiceOver)
    /// always drives the action list, so the two never disagree.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === categories, categories.selectedRow >= 0 else { return }
        selectCategory(categories.selectedRow)
    }

    /// A click on an action picks it (keyboard: ↑↓ then Return).
    @objc private func actionClicked() {
        if actions.clickedRow >= 0 { pickSelected() }
    }

    private func pickSelected() {
        let row = actions.selectedRow
        guard rows.indices.contains(row), case .action(let action) = rows[row] else { return }
        onPick(action)
    }

    private func moveSelection(by delta: Int) {
        var row = actions.selectedRow
        repeat {
            row += delta
        } while rows.indices.contains(row) && { if case .header = rows[row] { return true } else { return false } }()
        guard rows.indices.contains(row) else { return }
        actions.selectRowIndexes([row], byExtendingSelection: false)
        actions.scrollRowToVisible(row)
    }

    // MARK: Search field

    func controlTextDidChange(_ obj: Notification) { reloadRows() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1); return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1); return true
        case #selector(NSResponder.insertNewline(_:)): pickSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if search.stringValue.isEmpty { dismiss(nil); view.window?.close() } else { search.stringValue = ""; reloadRows() }
            return true
        default:
            return false
        }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === categories ? ActionCatalog.Category.allCases.count : rows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard tableView === actions, rows.indices.contains(row), case .header = rows[row] else { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !self.tableView(tableView, isGroupRow: row)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === categories { return 26 }
        if case .header = rows[row] { return 24 }
        return isSearching ? 40 : 38
    }

    /// P13: the current category (and the highlighted action) always show, focused or not.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PanelSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === categories {
            let c = ActionCatalog.Category.allCases[row]
            return PickerCategoryCell(glyph: c.glyph, title: c.title, count: ActionCatalog.actions(in: c).count)
        }
        switch rows[row] {
        case .header(let c):
            let label = NSTextField(labelWithString: c.title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = WandColors.secondaryText
            return label
        case .action(let a):
            return PickerActionCell(cap: ActionCatalog.cap(a), title: a.displayTitle, subtitle: a.useText,
                                    trailing: isSearching ? ActionCatalog.home(of: a).title : nil, isCurrent: a == current)
        }
    }
}

/// A 1 pt separator line without an intrinsic size (NSBox separators have one, which fights
/// the vertical constraints here).
final class HairlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

/// Catches ⌘1–8 for the categories.
private final class PickerRootView: NSView {
    var onCategoryShortcut: ((Int) -> Void)?

    /// Number-row key codes of 1…8 (independent of the keyboard layout's characters).
    private static let digitKeyCodes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8]

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .keyDown, mods == .command,
           let digit = Self.digitKeyCodes[event.keyCode] ?? event.charactersIgnoringModifiers.flatMap(Int.init),
           (1...8).contains(digit) {
            onCategoryShortcut?(digit - 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // F4: an opaque background under everything (the arrow keeps the system material).
    override func draw(_ dirtyRect: NSRect) {
        WandColors.pickerBackground.setFill()
        dirtyRect.fill()
    }
}

private final class PickerCategoryCell: NSTableCellView {
    init(glyph: String, title: String, count: Int) {
        super.init(frame: .zero)
        let g = NSTextField(labelWithString: glyph)
        g.font = .systemFont(ofSize: 11, weight: .semibold)
        g.textColor = WandColors.accentText
        g.alignment = .center
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 12.5)
        let n = NSTextField(labelWithString: "\(count)")
        n.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        n.textColor = WandColors.secondaryText
        for v in [g, t, n] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            g.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            g.widthAnchor.constraint(equalToConstant: 18),
            g.centerYAnchor.constraint(equalTo: centerYAnchor),
            t.leadingAnchor.constraint(equalTo: g.trailingAnchor, constant: 6),
            t.centerYAnchor.constraint(equalTo: centerYAnchor),
            n.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            n.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityLabel("\(title), \(count)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private final class PickerActionCell: NSTableCellView {
    init(cap: String, title: String, subtitle: String, trailing: String?, isCurrent: Bool) {
        super.init(frame: .zero)
        let capView = KeyCapView(cap, dashed: false)
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13)
        t.lineBreakMode = .byTruncatingTail
        let s = NSTextField(labelWithString: subtitle)
        s.font = .systemFont(ofSize: 11)
        s.textColor = WandColors.secondaryText
        s.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: subtitle.isEmpty ? [t] : [t, s])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        var views: [NSView] = [capView, stack]
        let tail: NSView?
        if let trailing = trailing {
            let l = NSTextField(labelWithString: trailing)
            l.font = .systemFont(ofSize: 10.5)
            l.textColor = WandColors.secondaryText
            tail = l
        } else if isCurrent {
            let check = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: tr("picker.current")) ?? NSImage())
            check.contentTintColor = .controlAccentColor
            tail = check
        } else {
            tail = nil
        }
        if let tail = tail { views.append(tail) }
        for v in views { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        var c = [
            capView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            capView.centerYAnchor.constraint(equalTo: centerYAnchor),
            capView.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            stack.leadingAnchor.constraint(equalTo: capView.trailingAnchor, constant: 9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]
        if let tail = tail {
            c += [tail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                  tail.centerYAnchor.constraint(equalTo: centerYAnchor),
                  stack.trailingAnchor.constraint(lessThanOrEqualTo: tail.leadingAnchor, constant: -8)]
        } else {
            c.append(stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10))
        }
        NSLayoutConstraint.activate(c)
        setAccessibilityLabel([title, subtitle, isCurrent ? tr("picker.current") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
