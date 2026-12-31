import AppKit
import BrowserCore

/// The results list: F3 / F4 and Return act on the cursor row (029 FR-019).
@MainActor
final class FindResultsTable: NSTableView {
    var onGoTo: (() -> Void)?
    var onView: (() -> Void)?
    var onEdit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        if flags.isEmpty, let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first {
            switch Int(scalar.value) {
            case NSF3FunctionKey: onView?(); return
            case NSF4FunctionKey: onEdit?(); return
            case 0x0D, 0x03: onGoTo?(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

/// The Find File sheet (029 FR-002–FR-004, FR-016–FR-019, contracts/find-file-ui.md, research R7): one
/// panel whose content is the query form or the results view. It holds no search state: the coordinator
/// tells it what to show and hears what the user picks.
@MainActor
final class FindFileSheet: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let panel: NSPanel

    // What the user picks.
    var onFind: ((FindQuery) -> Void)?
    var onCancelForm: (() -> Void)?
    var onStopOrClose: (() -> Void)?
    var onGoTo: ((Int) -> Void)?
    var onView: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?
    var onPanel: (() -> Void)?
    var onNewSearch: (() -> Void)?
    /// 049 FR-026: In Background while the search runs.
    var onBackground: (() -> Void)?
    /// The rows the results view shows (the coordinator's list).
    var items: () -> [FoundItem] = { [] }

    private static let formWidth: CGFloat = 580
    private static let resultsSize = NSSize(width: 760, height: 500)
    private let home = FileManager.default.homeDirectoryForCurrentUser

    // MARK: Form controls

    private let formView = NSView()
    private let kinds = NSSegmentedControl(labels: FindKinds.allCases.map(FindText.kind), trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let maskField = NSTextField()
    private let textField = NSTextField()
    private let caseBox = NSButton(checkboxWithTitle: FindText.caseSensitive, target: nil, action: nil)
    private let wordsBox = NSButton(checkboxWithTitle: FindText.wholeWords, target: nil, action: nil)
    private let regexBox = NSButton(checkboxWithTitle: FindText.regex, target: nil, action: nil)
    private let scopePopup = NSPopUpButton()
    private let hiddenBox = NSButton(checkboxWithTitle: FindText.includeHidden, target: nil, action: nil)
    private let linksBox = NSButton(checkboxWithTitle: FindText.followLinks, target: nil, action: nil)
    private let cloudBox = NSButton(checkboxWithTitle: FindText.skipCloudOnly, target: nil, action: nil)
    private let dateBox = NSButton(checkboxWithTitle: FindText.modifiedAfter, target: nil, action: nil)
    private let datePicker = NSDatePicker()
    private let sizeBox = NSButton(checkboxWithTitle: FindText.largerThan, target: nil, action: nil)
    private let sizeField = NSTextField()
    private let unitPopup = NSPopUpButton()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let findButton = NSButton(title: FindText.find, target: nil, action: nil)
    private let cancelButton = NSButton(title: L10n.tr("common.cancel"), target: nil, action: nil)

    // MARK: Results controls

    private let resultsView = NSView()
    private let headerLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let readingLabel = NSTextField(labelWithString: "")
    private let countsLabel = NSTextField(wrappingLabelWithString: "")
    let table = FindResultsTable()
    private let scroll = NSScrollView()
    private let nothingLabel = NSTextField(labelWithString: FindText.nothingFound)
    private let newSearchButton = NSButton(title: FindText.newSearch, target: nil, action: nil)
    private let viewButton = NSButton(title: FindText.view, target: nil, action: nil)
    private let editButton = NSButton(title: FindText.edit, target: nil, action: nil)
    private let panelButton = NSButton(title: FindText.panel, target: nil, action: nil)
    private let stopButton = NSButton(title: FindText.stop, target: nil, action: nil)
    private let goToButton = NSButton(title: FindText.goTo, target: nil, action: nil)
    private let backgroundButton = NSButton(title: ActivityText.inBackground, target: nil, action: nil)
    private var running = false

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.formWidth, height: 420), styleMask: [.titled],
                        backing: .buffered, defer: true)
        super.init()
        panel.title = FindText.title
        panel.setAccessibilityLabel(FindText.sheetLabel)
        buildForm()
        buildResults()
    }

    // MARK: - Form

    private func buildForm() {
        kinds.target = self
        kinds.action = #selector(formChanged(_:))
        kinds.setAccessibilityLabel(FindText.kindLabel)
        maskField.placeholderString = FindText.maskPlaceholder
        maskField.setAccessibilityLabel(FindText.maskLabel)
        textField.setAccessibilityLabel(FindText.textLabel)
        for field in [maskField, textField, sizeField] {
            field.delegate = self
            field.target = self
            field.action = #selector(findPressed(_:))
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for box in [caseBox, wordsBox, regexBox, hiddenBox, linksBox, cloudBox, dateBox, sizeBox] {
            box.target = self
            box.action = #selector(formChanged(_:))
        }
        scopePopup.target = self
        scopePopup.action = #selector(formChanged(_:))
        scopePopup.setAccessibilityLabel(FindText.scopeLabel)
        datePicker.datePickerStyle = .textFieldAndStepper
        datePicker.datePickerElements = .yearMonthDay
        datePicker.dateValue = Date()
        datePicker.setAccessibilityLabel(FindText.modifiedAfter)
        sizeField.stringValue = "1"
        sizeField.setAccessibilityLabel(FindText.largerThan)
        sizeField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        for unit in FindText.SizeUnit.allCases {
            unitPopup.addItem(withTitle: unit.title)
            unitPopup.lastItem?.tag = unit.rawValue
        }
        unitPopup.selectItem(withTag: FindText.SizeUnit.mb.rawValue)
        unitPopup.target = self
        unitPopup.action = #selector(formChanged(_:))
        for (control, key) in [(kinds, "tip.find.kinds"), (maskField, "tip.find.mask"), (textField, "tip.find.text"),
                               (caseBox, "tip.find.case"), (wordsBox, "tip.find.words"), (regexBox, "tip.find.regex"),
                               (scopePopup, "tip.find.scope"), (hiddenBox, "tip.find.hidden"), (linksBox, "tip.find.links"),
                               (cloudBox, "tip.find.cloud"), (dateBox, "tip.find.date"), (datePicker, "tip.find.date"),
                               (sizeBox, "tip.find.size"), (sizeField, "tip.find.size"), (unitPopup, "tip.find.unit")]
            as [(NSControl, String)] {
            control.toolTip = L10n.tr(key)
        }
        // The date picker's arrows are a control of their own inside it, and don't take its tooltip.
        for arrows in datePicker.subviews { arrows.toolTip = datePicker.toolTip }

        let hint = NSTextField(wrappingLabelWithString: FindText.hint)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = Self.formWidth - 40
        errorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        errorLabel.preferredMaxLayoutWidth = Self.formWidth - 40

        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        findButton.target = self
        findButton.action = #selector(findPressed(_:))
        findButton.keyEquivalent = "\r"
        cancelButton.setStandardTip()
        findButton.setTip(L10n.tr("tip.find.find"))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, findButton])
        buttons.spacing = 8

        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 8
            return stack
        }
        let grid = NSGridView(views: [
            [label(FindText.kindLabel), kinds],
            [label(FindText.maskLabel), maskField],
            [label(FindText.textLabel), textField],
            [NSGridCell.emptyContentView, row([caseBox, wordsBox, regexBox])],
            [label(FindText.scopeLabel), scopePopup],
            [NSGridCell.emptyContentView, hiddenBox],
            [NSGridCell.emptyContentView, linksBox],
            [NSGridCell.emptyContentView, cloudBox],
            [NSGridCell.emptyContentView, row([dateBox, datePicker])],
            [NSGridCell.emptyContentView, row([sizeBox, sizeField, unitPopup])],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        maskField.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        textField.widthAnchor.constraint(equalTo: maskField.widthAnchor).isActive = true
        scopePopup.widthAnchor.constraint(lessThanOrEqualTo: maskField.widthAnchor).isActive = true

        let title = NSTextField(labelWithString: FindText.title)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        let stack = NSStackView(views: [title, grid, hint, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        for view in [hint, errorLabel, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        formView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: formView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: formView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: formView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: formView.bottomAnchor),
            formView.widthAnchor.constraint(equalToConstant: Self.formWidth),
        ])
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    /// Shows the form filled with `query`; Search in offers the pane's places.
    func showForm(query: FindQuery, context: FindScopeContext) {
        kinds.selectedSegment = FindKinds.allCases.firstIndex(of: query.kinds) ?? 0
        maskField.stringValue = query.masks
        textField.stringValue = query.text
        caseBox.state = query.caseSensitive ? .on : .off
        wordsBox.state = query.wholeWords ? .on : .off
        regexBox.state = query.regex ? .on : .off
        scopePopup.removeAllItems()
        let menu = scopePopup.menu
        menu?.autoenablesItems = false
        for scope in FindScope.allCases {
            let item = NSMenuItem(title: FindText.scope(scope, current: context.currentFolder, home: home),
                                  action: nil, keyEquivalent: "")
            item.representedObject = ScopeBox(scope)
            item.isEnabled = context.offers(scope)
            menu?.addItem(item)
        }
        let fitted = query.fitting(context)
        scopePopup.selectItem(at: FindScope.allCases.firstIndex(of: fitted.scope) ?? 0)
        hiddenBox.state = query.includeHidden ? .on : .off
        linksBox.state = query.followLinks ? .on : .off
        cloudBox.state = query.skipCloudOnly ? .on : .off
        dateBox.state = query.modifiedAfter != nil ? .on : .off
        if let date = query.modifiedAfter { datePicker.dateValue = date }
        sizeBox.state = query.largerThan != nil ? .on : .off
        if let bytes = query.largerThan, bytes > 0 {
            let unit = FindText.SizeUnit.allCases.last { bytes % $0.bytes == 0 } ?? .kb
            unitPopup.selectItem(withTag: unit.rawValue)
            sizeField.stringValue = L10n.number(Int(bytes / unit.bytes))
        }
        switchContent(to: formView, size: nil)
        panel.initialFirstResponder = maskField
        panel.makeFirstResponder(maskField)
        maskField.selectText(nil)
        revalidate()
    }

    /// The query as the form reads now.
    private var formQuery: FindQuery {
        var query = FindQuery()
        query.kinds = FindKinds.allCases[max(kinds.selectedSegment, 0)]
        query.masks = maskField.stringValue
        query.text = FindQuery.singleLine(textField.stringValue)
        query.caseSensitive = caseBox.state == .on
        query.wholeWords = wordsBox.state == .on
        query.regex = regexBox.state == .on
        query.scope = (scopePopup.selectedItem?.representedObject as? ScopeBox)?.scope ?? .currentAndSubfolders
        query.includeHidden = hiddenBox.state == .on
        query.followLinks = linksBox.state == .on
        query.skipCloudOnly = cloudBox.state == .on
        query.modifiedAfter = dateBox.state == .on ? datePicker.dateValue : nil
        if sizeBox.state == .on {
            let unit = FindText.SizeUnit(rawValue: unitPopup.selectedTag()) ?? .mb
            let typed = sizeField.stringValue.replacingOccurrences(of: L10n.locale.groupingSeparator ?? ",", with: "")
            query.largerThan = FindText.bytes(typed, unit: unit) ?? 0
        }
        return query
    }

    private func revalidate() {
        let query = formQuery
        let textOn = query.kinds != .folders
        for control in [textField, caseBox, wordsBox, regexBox] as [NSControl] { control.isEnabled = textOn }
        datePicker.isEnabled = dateBox.state == .on
        sizeField.isEnabled = sizeBox.state == .on
        unitPopup.isEnabled = sizeBox.state == .on
        let issue = query.validate()
        let message = issue.map(FindText.issue)
        if message != (errorLabel.isHidden ? nil : errorLabel.stringValue) {
            errorLabel.stringValue = message ?? ""
            errorLabel.isHidden = message == nil
            if let message { announce(message) }
        }
        let field: NSTextField = issue == .invalidSize ? sizeField : textField
        field.setAccessibilityHelp(message)
        findButton.isEnabled = issue == nil
        fitToContent()
    }

    func controlTextDidChange(_ obj: Notification) {
        revalidate()
    }

    @objc private func formChanged(_ sender: Any?) {
        revalidate()
    }

    @objc private func findPressed(_ sender: Any?) {
        // Return in a field sends its action; losing focus does not count.
        if sender is NSTextField, NSApp.currentEvent?.type != .keyDown { return }
        let query = formQuery
        guard query.validate() == nil else { return }
        onFind?(query)
    }

    @objc private func cancelPressed(_ sender: Any?) {
        onCancelForm?()
    }

    // MARK: - Results

    private func buildResults() {
        headerLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        headerLabel.preferredMaxLayoutWidth = Self.resultsSize.width - 40
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        readingLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        readingLabel.textColor = .secondaryLabelColor
        readingLabel.lineBreakMode = .byTruncatingMiddle
        readingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countsLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countsLabel.preferredMaxLayoutWidth = Self.resultsSize.width - 40
        countsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        table.style = .fullWidth
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 20
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel(FindText.resultsLabel)
        table.onGoTo = { [weak self] in self?.goTo() }
        table.onView = { [weak self] in self?.viewPressed(nil) }
        table.onEdit = { [weak self] in self?.editPressed(nil) }
        for (id, title, width) in [("name", L10n.tr("panel.row.name"), 260.0), ("folder", FindText.folderColumn, 300.0),
                                   ("size", L10n.tr("panel.row.size"), 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = 60
            if id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        nothingLabel.textColor = .secondaryLabelColor
        nothingLabel.isHidden = true
        nothingLabel.translatesAutoresizingMaskIntoConstraints = false

        newSearchButton.target = self
        newSearchButton.action = #selector(newSearchPressed(_:))
        newSearchButton.keyEquivalent = "n"
        newSearchButton.keyEquivalentModifierMask = .command
        viewButton.target = self
        viewButton.action = #selector(viewPressed(_:))
        viewButton.toolTip = TooltipText.with(L10n.tr("tip.find.view"), key: "F3")
        editButton.target = self
        editButton.action = #selector(editPressed(_:))
        editButton.toolTip = TooltipText.with(L10n.tr("tip.find.edit"), key: "F4")
        panelButton.target = self
        panelButton.action = #selector(panelPressed(_:))
        panelButton.keyEquivalent = "p"
        panelButton.keyEquivalentModifierMask = .command
        stopButton.target = self
        stopButton.action = #selector(stopPressed(_:))
        stopButton.keyEquivalent = "\u{1b}"
        goToButton.target = self
        goToButton.action = #selector(goToPressed(_:))
        goToButton.keyEquivalent = "\r"
        newSearchButton.setTip(L10n.tr("tip.find.newSearch"))
        panelButton.setTip(L10n.tr("tip.find.panel"))
        goToButton.setTip(L10n.tr("tip.find.goTo"))
        stopButton.setTip(L10n.tr("tip.find.stop"))
        backgroundButton.target = self
        backgroundButton.action = #selector(backgroundPressed(_:))
        backgroundButton.toolTip = L10n.tr("tip.transfer.background")
        backgroundButton.isHidden = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [newSearchButton, viewButton, editButton, panelButton, spacer, backgroundButton,
                                          stopButton, goToButton])
        buttons.spacing = 8

        let progress = NSStackView(views: [spinner, readingLabel])
        progress.spacing = 6
        let stack = NSStackView(views: [headerLabel, progress, countsLabel, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerLabel, progress, countsLabel, scroll, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        resultsView.addSubview(stack)
        resultsView.addSubview(nothingLabel)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: resultsView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: resultsView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: resultsView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: resultsView.bottomAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            nothingLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            nothingLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    /// Turns the sheet into the results view (FR-016).
    func showResults(header: String) {
        headerLabel.stringValue = header
        headerLabel.setAccessibilityLabel(header)
        readingLabel.stringValue = ""
        countsLabel.stringValue = FindText.counts(checked: 0, folders: 0, files: 0)
        nothingLabel.isHidden = true
        setRunning(true)
        table.reloadData()
        switchContent(to: resultsView, size: Self.resultsSize)
        panel.makeFirstResponder(table)
        renderButtons()
    }

    /// Shows the results view again after View / Edit, with what was found meanwhile.
    func reshowResults() {
        table.reloadData()
        if table.selectedRow < 0, table.numberOfRows > 0 {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        panel.makeFirstResponder(table)
        renderButtons()
    }

    /// New rows at the end; the cursor and the scroll position stay (FR-018).
    func appendRows(from oldCount: Int, to newCount: Int) {
        guard newCount > oldCount else { return }
        table.insertRows(at: IndexSet(integersIn: oldCount..<newCount), withAnimation: [])
        if table.selectedRow < 0 {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        renderButtons()
    }

    func setProgress(reading folder: String?, counts: String) {
        readingLabel.stringValue = folder.map { FindText.reading($0, home: home) } ?? ""
        countsLabel.stringValue = counts
    }

    /// The end line (FR-017); "Nothing found" when the list is empty.
    func setEnded(line: String) {
        setRunning(false)
        readingLabel.stringValue = ""
        countsLabel.stringValue = line
        nothingLabel.isHidden = !items().isEmpty
        renderButtons()
    }

    private func setRunning(_ on: Bool) {
        running = on
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        stopButton.title = on ? FindText.stop : FindText.close
        backgroundButton.isHidden = !on
        if on { stopButton.setTip(L10n.tr("tip.find.stop")) } else { stopButton.setStandardTip() }
    }

    /// The cursor row, or -1.
    var cursorRow: Int { table.selectedRow }

    private func renderButtons() {
        let rows = items()
        let row = table.selectedRow
        let item = rows.indices.contains(row) ? rows[row] : nil
        let isFile = item.map { $0.entry.kind == .file || $0.entry.kind == .linkToFile } ?? false
        viewButton.isEnabled = isFile
        editButton.isEnabled = isFile
        goToButton.isEnabled = item != nil
        panelButton.isEnabled = !rows.isEmpty
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard table.clickedRow >= 0 else { return }
        goTo()
    }

    private func goTo() {
        let row = table.selectedRow
        guard items().indices.contains(row) else { return }
        onGoTo?(row)
    }

    @objc private func goToPressed(_ sender: Any?) { goTo() }
    @objc private func stopPressed(_ sender: Any?) { onStopOrClose?() }
    @objc private func panelPressed(_ sender: Any?) {
        guard !items().isEmpty else { return }
        onPanel?()
    }
    @objc private func newSearchPressed(_ sender: Any?) { onNewSearch?() }
    @objc private func backgroundPressed(_ sender: Any?) { if running { onBackground?() } }
    /// Tests: In Background.
    func pressBackground() { backgroundPressed(nil) }

    @objc private func viewPressed(_ sender: Any?) {
        guard viewButton.isEnabled else { return }
        onView?(table.selectedRow)
    }

    @objc private func editPressed(_ sender: Any?) {
        guard editButton.isEnabled else { return }
        onEdit?(table.selectedRow)
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        items().count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let rows = items()
        guard let tableColumn, rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let id = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? makeCell(id)
        switch id.rawValue {
        case "name":
            cell.textField?.stringValue = item.entry.name
            cell.imageView?.image = IconProvider.shared.icon(for: item.entry)
            cell.setAccessibilityLabel(FindText.rowLabel(item))
        case "folder":
            cell.textField?.stringValue = item.relativeFolder
        default:
            cell.textField?.stringValue = SizeText.string(for: item.entry)
        }
        cell.textField?.textColor = item.entry.isHidden ? .secondaryLabelColor : .labelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        renderButtons()
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = id.rawValue == "folder" ? .byTruncatingHead : .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(text)
        cell.textField = text
        if id.rawValue == "name" {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyDown
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
            ])
        } else {
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            if id.rawValue == "size" {
                text.alignment = .right
                text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            }
        }
        NSLayoutConstraint.activate([
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - Panel

    private func switchContent(to view: NSView, size: NSSize?) {
        if panel.contentView !== view {
            panel.contentView = view
        }
        if let size {
            setContentSize(size)
        } else {
            fitToContent()
        }
    }

    /// Sizes the form to its content, keeping the top edge.
    private func fitToContent() {
        guard panel.contentView === formView else { return }
        formView.layoutSubtreeIfNeeded()
        setContentSize(formView.fittingSize)
    }

    private func setContentSize(_ size: NSSize) {
        let wanted = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        var frame = panel.frame
        guard abs(frame.height - wanted.height) > 0.5 || abs(frame.width - wanted.width) > 0.5 else { return }
        frame.origin.y += frame.height - wanted.height
        frame.origin.x += (frame.width - wanted.width) / 2
        frame.size = wanted
        panel.setFrame(frame, display: true, animate: false)
    }

    func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// A scope in a menu item's `representedObject`.
private final class ScopeBox: NSObject {
    let scope: FindScope
    init(_ scope: FindScope) { self.scope = scope }
}
