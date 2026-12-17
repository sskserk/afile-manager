import AppKit
import BrowserCore

/// 050 FR-100–FR-102: Settings › Archives. Each control saves its own key at once (`ArchiveSettingsStore`); the
/// windows follow (Return opens archives, the Compressed column). Also the archive libraries and their licences
/// (constitution 6.0.0: licences in the bundle and listed in the app).
@MainActor
final class ArchiveSettingsViewController: NSViewController {
    private let store: PreferenceStore = UserDefaults.standard
    private let formatPopup = NSPopUpButton()
    private let levelPopup = NSPopUpButton()
    private let namingPopup = NSPopUpButton()
    private let leaveOutField = NSTextField()
    private let readBack = NSButton(checkboxWithTitle: ArchiveText.settingsReadBack, target: nil, action: nil)
    private let quick = NSButton(checkboxWithTitle: ArchiveText.settingsQuick, target: nil, action: nil)
    private let solid = NSButton(checkboxWithTitle: ArchiveText.settingsSolid, target: nil, action: nil)
    private let returnOpens = NSButton(checkboxWithTitle: ArchiveText.settingsReturnOpens, target: nil, action: nil)
    private let showCompressed = NSButton(checkboxWithTitle: ArchiveText.settingsShowCompressed, target: nil, action: nil)

    override func loadView() {
        title = ArchiveText.settingsTab
        let s = ArchiveSettingsStore.load(from: store)
        for format in ArchiveFormat.creatable { formatPopup.addItem(withTitle: format.displayName) }
        formatPopup.selectItem(at: ArchiveFormat.creatable.firstIndex(of: s.format) ?? 0)
        for level in ArchiveLevel.allCases { levelPopup.addItem(withTitle: level.label) }
        levelPopup.selectItem(at: ArchiveLevel.allCases.firstIndex(of: s.level) ?? 2)
        for naming in ArchiveNaming.allCases { namingPopup.addItem(withTitle: naming.label) }
        namingPopup.selectItem(at: ArchiveNaming.allCases.firstIndex(of: s.naming) ?? 0)
        leaveOutField.stringValue = s.leaveOut
        leaveOutField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        readBack.state = s.readBack ? .on : .off
        quick.state = s.quickWithoutSheet ? .on : .off
        solid.state = s.solid7z ? .on : .off
        returnOpens.state = s.returnOpens ? .on : .off
        showCompressed.state = s.showCompressed ? .on : .off
        for (control, label) in [(formatPopup, ArchiveText.formatLabel), (levelPopup, ArchiveText.compressionLabel),
                                 (namingPopup, ArchiveText.settingsNameAfter), (leaveOutField, ArchiveText.settingsLeaveOut)]
            as [(NSControl, String)] {
            control.target = self
            control.action = #selector(changed)
            control.setAccessibilityLabel(label)
            control.toolTip = label
        }
        for box in [readBack, quick, solid, returnOpens, showCompressed] {
            box.target = self
            box.action = #selector(changed)
            box.toolTip = box.title
        }

        let grid = NSGridView()
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        func heading(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            grid.addRow(with: [label, NSGridCell.emptyContentView])
        }
        func row(_ label: String?, _ view: NSView) {
            let l: NSView = label.map { NSTextField(labelWithString: $0) } ?? NSGridCell.emptyContentView
            grid.addRow(with: [l, view])
        }
        heading(ArchiveText.settingsNew)
        row(ArchiveText.formatLabel, formatPopup)
        row(ArchiveText.compressionLabel, levelPopup)
        row(ArchiveText.settingsNameAfter, namingPopup)
        row(ArchiveText.settingsLeaveOut, leaveOutField)
        row(nil, readBack)
        row(nil, quick)
        row(nil, solid)
        heading(ArchiveText.settingsOpening)
        row(nil, returnOpens)
        row(nil, showCompressed)
        heading(ArchiveText.settingsLibraries)
        for library in ArchiveLibraries.all {
            let button = NSButton(title: "\(library.name) \(library.version) · \(library.licence)", target: self,
                                  action: #selector(showLicence(_:)))
            button.bezelStyle = .inline
            button.identifier = NSUserInterfaceItemIdentifier(library.licenceFile)
            button.toolTip = library.licence
            row(nil, button)
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            container.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
        ])
        view = container
    }

    @objc private func changed() {
        var s = ArchiveSettings()
        s.format = ArchiveFormat.creatable[max(0, formatPopup.indexOfSelectedItem)]
        s.level = ArchiveLevel.allCases[max(0, levelPopup.indexOfSelectedItem)]
        s.naming = ArchiveNaming.allCases[max(0, namingPopup.indexOfSelectedItem)]
        s.leaveOut = leaveOutField.stringValue
        s.readBack = readBack.state == .on
        s.quickWithoutSheet = quick.state == .on
        s.solid7z = solid.state == .on
        s.returnOpens = returnOpens.state == .on
        s.showCompressed = showCompressed.state == .on
        ArchiveSettingsStore.save(s, to: store)
        for window in NSApp.windows {
            (window.windowController as? MainWindowController)?.archiveSettingsChanged()
        }
    }

    /// A library's licence text, from the bundle's Resources/Licenses (scripts/bundle.sh).
    @objc private func showLicence(_ sender: NSButton) {
        guard let file = sender.identifier?.rawValue, let window = view.window else { return }
        let url = Bundle.main.resourceURL?.appending(path: "Licenses/" + file)
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? sender.title
        let alert = NSAlert()
        alert.messageText = sender.title
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        let textView = NSTextView(frame: scroll.bounds)
        textView.string = text
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: L10n.tr("common.close"))
        alert.beginSheetModal(for: window)
    }
}
