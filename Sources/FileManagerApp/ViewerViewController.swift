import AppKit
import BrowserCore
import PDFKit

/// Token colors (009 contracts/viewer-ui.md): the icon's navy, cyan and yellow family, with a
/// light and a dark set; dynamic, so an appearance switch recolors at once.
@MainActor
enum SyntaxTheme {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    static let italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)

    private static let comment = dynamic(light: 0x6E7781, dark: 0x8B949E)
    private static let string = dynamic(light: 0x9A5B00, dark: 0xF2C94C)
    private static let number = dynamic(light: 0x7A3E9D, dark: 0xD2A8FF)
    private static let keyword = dynamic(light: 0x0B4F9C, dark: 0x6CB6FF)
    private static let type = dynamic(light: 0x0E7C86, dark: 0x56D4DD)
    private static let key = dynamic(light: 0x1F3A8A, dark: 0x9CDCFE)

    static func color(_ kind: SyntaxTokenKind) -> NSColor {
        switch kind {
        case .comment: comment
        case .string, .code: string
        case .number: number
        case .keyword, .tag, .heading: keyword
        case .type, .attribute, .link: type
        case .key: key
        case .emphasis: .textColor
        }
    }

    static func font(_ kind: SyntaxTokenKind) -> NSFont {
        switch kind {
        case .heading: boldFont
        case .emphasis: italicFont
        default: font
        }
    }

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

/// The viewer's text view: TextKit 2, monospaced. Keys the viewer handles come first.
@MainActor
final class ViewerTextView: NSTextView {
    /// Returns true when the viewer handled the key.
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// The viewer's root view; it takes the keyboard in Media mode so the viewer's keys still work.
@MainActor
final class ViewerRootView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// Norton Commander's top line, in the function key bar's band color.
@MainActor
final class TopLineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        FunctionKeyPalette.bar.setFill()
        bounds.fill()
    }
}

/// What a background read hands back.
struct LoadedFile: Sendable {
    let head: FileHead
    let mode: ViewerMode
    let media: MediaKind?
    let decoded: DecodedText?
    let language: SyntaxLanguage
    /// The file's stamp, taken before its bytes were read (the editor checks it at save, 010/011).
    var stamp: FileStamp? = nil

    /// The editor's start after a switch from the viewer (011): the switch's own read, as text.
    init(editing start: EditorStart, url: URL) {
        let sniff = [UInt8](start.head.data.prefix(ViewerLimits.sniffBytes))
        let firstLine = String(start.decoded.text.prefix(200).split(whereSeparator: \.isNewline).first ?? "")
        self.init(head: start.head, mode: .text, media: ContentSniffer.mediaKind(head: sniff, fileName: url.lastPathComponent),
                  decoded: start.decoded, language: SyntaxLanguage.detect(fileName: url.lastPathComponent, firstLine: firstLine),
                  stamp: start.stamp)
    }

    init(head: FileHead, mode: ViewerMode, media: MediaKind?, decoded: DecodedText?, language: SyntaxLanguage,
         stamp: FileStamp? = nil) {
        self.head = head
        self.mode = mode
        self.media = media
        self.decoded = decoded
        self.language = language
        self.stamp = stamp
    }
}

/// How a viewer or editor starts after an F6 switch (011): the other mode's read (editor), the mode
/// to show, the place in the text and wrap. A fresh F3 / F4 starts from the defaults, except wrap,
/// which is the one last chosen (015 extension, saved with the session).
struct FileViewStart {
    var preloaded: LoadedFile?
    var mode: ViewerMode?
    var place: TextPlace?
    var wrap = false
}

/// F3's viewer (009): Norton Commander style, it takes over the main window's content in place of
/// both panes, with a top status line and its own function keys in the bar. Read-only: text is
/// colored lazily by the app's own tokenizer, binary files show as hex, images and PDFs inline.
/// Nothing is written and nothing goes to another app. 010's editor builds on it.
@MainActor
class ViewerViewController: NSViewController, NSMenuItemValidation, ViewerCommands {
    let url: URL
    /// Asks the main window to bring the panes back.
    var onClose: (() -> Void)?
    /// The function key row or the top line changed.
    var onStateChange: (() -> Void)?
    /// 015 extension: the user toggled wrap (the next fresh viewer or editor starts with it).
    var onWrapChange: ((Bool) -> Void)?
    /// F6 (011): show this viewer or editor in place of this one; the panes stay hidden.
    var onSwitch: ((ViewerViewController) -> Void)?
    /// A switch is being prepared (the re-read, or the unsaved-changes prompt): F6 waits.
    var switching = false
    /// 030 stage 1: a server file's private copy is viewed only; F6 to the editor comes with US5 (its saves
    /// must reach the server).
    var allowsSwitch = true
    /// "Can't edit: …" after a refused F6, until the next switch, mode change or reload.
    private var switchNotice: String?
    private var start: FileViewStart

    let scrollView = NSScrollView()
    let textView = ViewerTextView(usingTextLayoutManager: true)
    private let topLine = TopLineView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var mediaView: NSView?

    var loaded: LoadedFile?
    private(set) var mode: ViewerMode = .text
    private(set) var highlighter: HighlightDocument?
    /// Line starts of the hex text (for the position).
    private var hexLines: LineMap?
    private var colored = IndexSet()
    private(set) var wrap = false
    private var loadToken = 0

    init(url: URL, start: FileViewStart = FileViewStart()) {
        self.url = url
        self.start = start
        self.wrap = start.wrap
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The editor (010) overrides these.
    var isEditor: Bool { false }
    var canEdit: Bool { false }
    var readLimit: Int { ViewerLimits.textBytes }
    var statusSuffix: String? { nil }
    func didLoad() {}

    /// Which of the two this is, for the top line, the menu and VoiceOver (011).
    var fileViewMode: FileViewMode { isEditor ? .editor : .viewer }

    /// The bar's row for this mode (009: Norton Commander's viewer keys).
    var functionKeyCells: [FunctionKeyCell] {
        FunctionKeyBar.viewerCells(ViewerKeyState(mode: mode, wrap: wrap, hasMedia: loaded?.media != nil),
                                   switchTo: isEditor ? .viewer : .editor)
    }

    /// What should have the keyboard while the viewer is shown.
    var focusView: NSView { mode == .media ? view : textView }

    // MARK: - Layout

    override func loadView() {
        let root = ViewerRootView()
        root.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.tr(isEditor ? "viewer.editorLabel" : "viewer.viewerLabel"))

        topLine.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.stringValue = url.path
        pathLabel.setAccessibilityLabel(L10n.tr("viewer.fileLabel"))
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.alignment = .right
        infoLabel.setAccessibilityLabel(L10n.tr("status.label"))
        infoLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        for label in [pathLabel, infoLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            topLine.addSubview(label)
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        configureTextView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.findBarPosition = .aboveContent
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipViewChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(clipViewChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: scrollView.contentView)

        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.isHidden = true

        for subview in [topLine, separator, scrollView, messageLabel] as [NSView] { root.addSubview(subview) }
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: root.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 24),
            pathLabel.leadingAnchor.constraint(equalTo: topLine.leadingAnchor, constant: 10),
            pathLabel.centerYAnchor.constraint(equalTo: topLine.centerYAnchor),
            infoLabel.leadingAnchor.constraint(greaterThanOrEqualTo: pathLabel.trailingAnchor, constant: 16),
            infoLabel.trailingAnchor.constraint(equalTo: topLine.trailingAnchor, constant: -10),
            infoLabel.centerYAnchor.constraint(equalTo: topLine.centerYAnchor),
            separator.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),
        ])
        view = root
        applyWrap()
        load()
    }

    private func configureTextView() {
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.allowsUndo = isEditor
        textView.font = SyntaxTheme.font
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.typingAttributes = [.font: SyntaxTheme.font, .foregroundColor: NSColor.textColor]
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.onKey = { [weak self] event in self?.handleKey(event) ?? false }
    }

    /// Stops observing; called when the panes come back.
    func tearDown() {
        NotificationCenter.default.removeObserver(self)
        loadToken += 1
        // The window's undo manager must not keep edits of a text view that is gone (011).
        if isEditor { textView.undoManager?.removeAllActions() }
    }

    // MARK: - Loading

    /// Reads the file off the main thread (FR-006); "Loading…" shows meanwhile.
    func load() {
        loadToken += 1
        let token = loadToken
        switchNotice = nil
        if let file = start.preloaded {
            // After F6 from the viewer (011): its fresh read; shown once the view is in the window.
            start.preloaded = nil
            showMessage(L10n.tr("panel.loading"))
            Task { [weak self] in
                guard let self, token == self.loadToken else { return }
                self.apply(file)
            }
            return
        }
        showMessage(L10n.tr("panel.loading"))
        let url = url
        let limit = readLimit
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<LoadedFile, Error> in
                Result { try ViewerViewController.read(url, limit: limit) }
            }.value
            guard let self, token == self.loadToken else { return }
            switch result {
            case .success(let file): self.apply(file)
            case .failure(let error): self.showMessage(Self.message(for: error, name: url.lastPathComponent, url: url))
            }
        }
    }

    nonisolated static func read(_ url: URL, limit: Int) throws -> LoadedFile {
        // The stamp first: a write between the two makes the editor's save ask (011 research R3).
        let stamp = FileStamp.read(url.resolvingSymlinksInPath())
        let head = try FileHead.read(url, limit: limit)
        let sniff = [UInt8](head.data.prefix(ViewerLimits.sniffBytes))
        let name = url.lastPathComponent
        let media = ContentSniffer.mediaKind(head: sniff, fileName: name)
        let mode = ContentSniffer.initialMode(head: sniff, fileName: name)
        let decoded = mode == .text ? TextDecoding.decode(head.data, truncated: head.isTruncated) : nil
        let firstLine = decoded.map { String($0.text.prefix(200).split(whereSeparator: \.isNewline).first ?? "") }
        return LoadedFile(head: head, mode: mode, media: media, decoded: decoded,
                          language: SyntaxLanguage.detect(fileName: name, firstLine: firstLine), stamp: stamp)
    }

    /// 019: `url` in a cloud drive names the drive's own problem (signed out, offline, …).
    static func message(for error: Error, name: String, url: URL? = nil) -> String {
        if let url, let problem = CloudProblem.classify(error),
           let drive = CloudDrives.locate(url) ?? CloudDrives.locate(url.resolvingSymlinksInPath()) {
            return CloudText.readFailed(name: name, drive: drive.name, app: drive.provider.appName, problem: problem)
        }
        let nsError = error as NSError
        let code = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? nsError.code
        switch code {
        case Int(EACCES), Int(EPERM), NSFileReadNoPermissionError:
            return L10n.tr("viewer.read.permission", name)
        case Int(ENOENT), NSFileReadNoSuchFileError, NSFileNoSuchFileError:
            return L10n.tr("viewer.read.gone", name)
        case Int(EISDIR):
            return L10n.tr("viewer.read.folder", name)
        default:
            return L10n.tr("viewer.read.other", name)
        }
    }

    private func apply(_ file: LoadedFile) {
        loaded = file
        didLoad()
        // After a switch (011): the mode asked for (the editor's text), and the place it had.
        var shown = start.mode ?? file.mode
        if shown == .media, file.media == nil { shown = file.mode }
        start.mode = nil
        show(shown)
        if let place = start.place, mode == .text {
            restore(place, caretIntoView: isEditor)
        }
        start.place = nil
    }

    func showMessage(_ text: String) {
        messageLabel.stringValue = text
        messageLabel.isHidden = false
        scrollView.isHidden = true
        mediaView?.isHidden = true
        updateStatus()
        view.window?.makeFirstResponder(view)
    }

    // MARK: - Modes

    /// Shows `mode` (FR-003): Text, Hex, or Media (images and PDFs only).
    func show(_ newMode: ViewerMode) {
        guard let file = loaded else { return }
        if newMode == .media, file.media == nil { return }
        mode = newMode
        switchNotice = nil
        messageLabel.isHidden = true
        colored = IndexSet()
        highlighter = nil
        hexLines = nil
        switch newMode {
        case .text:
            let decoded = file.decoded ?? TextDecoding.decode(file.head.data, truncated: file.head.isTruncated)
            if file.decoded == nil {
                loaded = LoadedFile(head: file.head, mode: file.mode, media: file.media, decoded: decoded,
                                    language: file.language)
            }
            setText(decoded.text)
            highlighter = HighlightDocument(language: file.language, text: textView.string as NSString)
            textView.setAccessibilityLabel(L10n.tr(isEditor && canEdit ? "viewer.ax.text" : "viewer.ax.readOnlyText", url.lastPathComponent))
            showTextArea()
            colorVisible()
        case .hex:
            setText(HexFormatter.format(file.head.data.prefix(ViewerLimits.hexBytes)))
            hexLines = LineMap(textView.string as NSString)
            textView.setAccessibilityLabel(L10n.tr("viewer.ax.hex", url.lastPathComponent))
            showTextArea()
        case .media:
            showMedia(file.media ?? .image)
        }
        updateStatus()
        onStateChange?()
    }

    private func setText(_ text: String) {
        // Loading text is not an edit (010).
        textView.isEditable = false
        let attributed = NSAttributedString(string: text, attributes: [.font: SyntaxTheme.font,
                                                                      .foregroundColor: NSColor.textColor])
        textView.textStorage?.setAttributedString(attributed)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
        textView.undoManager?.removeAllActions()
    }

    private func showTextArea() {
        mediaView?.isHidden = true
        scrollView.isHidden = false
        textView.isEditable = isEditor && canEdit && mode == .text
        view.window?.makeFirstResponder(textView)
    }

    private func showMedia(_ kind: MediaKind) {
        mediaView?.removeFromSuperview()
        scrollView.isHidden = true
        let media: NSView
        switch kind {
        case .pdf:
            let pdf = PDFView()
            pdf.autoScales = true
            pdf.document = PDFDocument(url: url)
            pdf.setAccessibilityLabel(L10n.tr("viewer.ax.pdf", url.lastPathComponent))
            if pdf.document == nil { return showMessage(L10n.tr("viewer.cantShowPDF", url.lastPathComponent)) }
            media = pdf
        case .image:
            guard let image = NSImage(contentsOf: url) else {
                return showMessage(L10n.tr("viewer.cantShowPicture", url.lastPathComponent))
            }
            let imageView = NSImageView(image: image)
            imageView.imageScaling = .scaleProportionallyDown
            imageView.setAccessibilityLabel(L10n.tr("viewer.ax.picture", url.lastPathComponent))
            media = imageView
        }
        media.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(media)
        NSLayoutConstraint.activate([
            media.topAnchor.constraint(equalTo: scrollView.topAnchor),
            media.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            media.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            media.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
        ])
        mediaView = media
        view.window?.makeFirstResponder(view)
    }

    /// Norton Commander's top line: the path on the left; position, size, encoding, language and
    /// mode on the right (FR-008).
    func updateStatus() {
        guard let file = loaded else {
            infoLabel.stringValue = ""
            return
        }
        let shown = mode == .hex ? min(file.head.data.count, ViewerLimits.hexBytes) : file.head.data.count
        var parts = [fileViewMode.label]
        if let position = positionText() { parts.append(position) }
        parts.append(ViewerStatus.line(totalSize: file.head.totalSize, shownBytes: shown, lines: nil,
                                       decoded: mode == .text ? file.decoded : nil, language: file.language.displayName,
                                       mode: mode, wrap: wrap))
        if let statusSuffix { parts.append(statusSuffix) }
        if let switchNotice { parts.append(switchNotice) }
        let text = parts.joined(separator: " · ")
        infoLabel.stringValue = text
        infoLabel.setAccessibilityValue(text)
    }

    /// "Line 12/420 (3%)" for the top visible line (the editor shows its caret instead).
    func positionText() -> String? {
        guard let lines = mode == .text ? highlighter?.lines : (mode == .hex ? hexLines : nil) else { return nil }
        return ViewerStatus.position(topLine: topVisibleLine(lines) + 1, lines: lines.count)
    }

    private func topVisibleLine(_ lines: LineMap) -> Int {
        let rect = textView.visibleRect
        guard rect.height > 0 else { return 0 }
        return lines.line(containing: textView.characterIndexForInsertion(at: NSPoint(x: 0, y: rect.minY + 8)))
    }

    // MARK: - Lazy coloring (research R3)

    @objc private func clipViewChanged(_ notification: Notification) {
        colorVisible()
        updateStatus()
    }

    /// Colors the lines on screen plus a margin that are not colored yet.
    func colorVisible() {
        guard mode == .text, let highlighter, highlighter.language != .plain, !scrollView.isHidden else { return }
        let rect = textView.visibleRect
        guard rect.height > 0 else { return }
        let top = textView.characterIndexForInsertion(at: NSPoint(x: 0, y: rect.minY))
        let bottom = textView.characterIndexForInsertion(at: NSPoint(x: 0, y: rect.maxY))
        let margin = 100
        let first = max(0, highlighter.lines.line(containing: top) - margin)
        let last = min(highlighter.lineCount, highlighter.lines.line(containing: bottom) + margin + 1)
        guard first < last else { return }
        var needed = IndexSet(integersIn: first..<last)
        needed.subtract(colored)
        guard !needed.isEmpty else { return }
        for range in needed.rangeView { color(lines: range) }
        colored.formUnion(needed)
    }

    /// Resets and colors `lines` (the editor recolors edited lines through here).
    func color(lines: Range<Int>) {
        guard let highlighter, let storage = textView.textStorage else { return }
        let text = storage.string as NSString
        guard lines.lowerBound < highlighter.lineCount else { return }
        let start = highlighter.lines.starts[lines.lowerBound]
        let end = lines.upperBound < highlighter.lineCount ? highlighter.lines.starts[lines.upperBound] : text.length
        let whole = NSRange(location: start, length: max(0, min(end, text.length) - start))
        let spans = highlighter.spans(lines: lines, text: text)
        storage.beginEditing()
        storage.addAttributes([.foregroundColor: NSColor.textColor, .font: SyntaxTheme.font], range: whole)
        storage.removeAttribute(.underlineStyle, range: whole)
        for span in spans where NSMaxRange(span.range) <= text.length {
            storage.addAttribute(.foregroundColor, value: SyntaxTheme.color(span.kind), range: span.range)
            if span.kind == .heading || span.kind == .emphasis {
                storage.addAttribute(.font, value: SyntaxTheme.font(span.kind), range: span.range)
            }
            if span.kind == .link {
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
            }
        }
        storage.endEditing()
    }

    /// The editor: forget colors from `line` on, so they are redone as they show.
    func forgetColors(from line: Int) {
        if let last = colored.last, last >= line { colored.remove(integersIn: line...last) }
    }

    // MARK: - Wrap

    private func applyWrap() {
        guard let container = textView.textContainer else { return }
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            container.widthTracksTextView = true
            textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
            container.size = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        updateStatus()
        colorVisible()
        onStateChange?()
    }

    // MARK: - Keys (contracts/viewer-ui.md)

    /// Norton Commander's viewer keys: F2 wrap, F3 / F10 / Escape quit, F4 hex, F7 search; and
    /// cmdr's bare W / 1 / 3 / 0 in the read-only viewer.
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        guard modifiers.isEmpty else { return false }
        let key = event.charactersIgnoringModifiers ?? ""
        let scalar = key.unicodeScalars.first.map { Int($0.value) } ?? 0
        if event.keyCode == 53 { // Escape
            if scrollView.isFindBarVisible {
                findAction(.hideFindInterface)
            } else {
                closeRequested()
            }
            return true
        }
        let editing = isEditor && textView.isEditable
        switch scalar {
        case NSF10FunctionKey:
            closeRequested()
            return true
        case NSF7FunctionKey:
            if mode != .media { findAction(.showFindInterface) }
            return true
        case NSF3FunctionKey where !editing:
            closeRequested()
            return true
        case NSF2FunctionKey:
            if editing { saveFileCommand(nil) } else if mode != .media { toggleWrapCommand(nil) }
            return true
        case NSF4FunctionKey where !editing:
            toggleHexCommand(nil)
            return true
        case NSF6FunctionKey:
            switchViewEditCommand(nil)
            return true
        default:
            break
        }
        if editing { return false }
        switch key.lowercased() {
        case "w" where mode != .media: toggleWrapCommand(nil)
        case "1": show(.text)
        case "3": show(.hex)
        case "0": show(.media)
        default: return false
        }
        return true
    }

    /// Escape / F3 / F10 / ⌘W (the editor asks about unsaved changes first).
    func closeRequested() {
        onClose?()
    }

    private func findAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        textView.performTextFinderAction(item)
    }

    // MARK: - Commands (responder chain; the bar's cells send the same selectors)

    @objc func quitViewerCommand(_ sender: Any?) { closeRequested() }

    @objc func toggleWrapCommand(_ sender: Any?) {
        guard mode != .media else { return }
        wrap.toggle()
        applyWrap()
        onWrapChange?(wrap)
    }

    /// F4: Hex, and back to Media for an image or PDF, else to Text.
    @objc func toggleHexCommand(_ sender: Any?) {
        guard loaded != nil, !(isEditor && canEdit) else { return }
        show(mode == .hex ? (loaded?.media != nil ? .media : .text) : .hex)
    }

    /// The editor saves (010); the viewer has nothing to save.
    @objc func saveFileCommand(_ sender: Any?) {}

    /// F6 (011): the viewer opens the editor on the same file and place; the editor overrides
    /// this to ask about unsaved changes and open the viewer.
    @objc func switchViewEditCommand(_ sender: Any?) {
        guard allowsSwitch, !switching, view.window?.attachedSheet == nil else { return }
        switching = true
        let place = mode == .text ? currentPlace() : nil
        let url = url
        let wrap = wrap
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { ViewEditSwitch.prepareEditor(at: url) }.value
            guard let self else { return }
            self.switching = false
            guard self.view.window != nil else { return } // quit meanwhile
            switch result {
            case .success(let start):
                let file = LoadedFile(editing: start, url: url)
                self.onSwitch?(EditorViewController(url: url, start: FileViewStart(preloaded: file, mode: .text,
                                                                                    place: place, wrap: wrap)))
            case .failure(let refusal):
                self.switchNotice = refusal.notice
                self.updateStatus()
                NSSound.beep()
                Self.announce(refusal.notice, in: self.view.window)
            }
        }
    }

    /// The place to carry to the other mode (Text mode only).
    func currentPlace() -> TextPlace? {
        guard mode == .text, let lines = highlighter?.lines else { return nil }
        let rect = textView.visibleRect
        let top = topVisibleLine(lines)
        let bottom = rect.height > 0
            ? lines.line(containing: textView.characterIndexForInsertion(at: NSPoint(x: 0, y: rect.maxY - 1)))
            : top
        let selection = textView.selectedRange()
        return TextPlace(topLine: top, visibleLines: bottom - top + 1, selectionStart: selection.location,
                         selectionLength: selection.length)
    }

    /// Puts `place` (clamped to the text as read now) back: selection, then the top line.
    private func restore(_ place: TextPlace, caretIntoView: Bool) {
        let text = textView.string as NSString
        let valid = place.restored(in: text, caretIntoView: caretIntoView)
        view.layoutSubtreeIfNeeded()
        textView.setSelectedRange(NSRange(location: valid.selectionStart, length: valid.selectionLength))
        scrollLine(toTop: valid.topLine)
        colorVisible()
        updateStatus()
    }

    /// Scrolls so `line` is the first one shown (TextKit 2: lay out up to it, then take its y).
    private func scrollLine(toTop line: Int) {
        guard line > 0, let lines = highlighter?.lines, line < lines.count,
              let layout = textView.textLayoutManager else { return }
        let documentStart = layout.documentRange.location
        guard let location = layout.location(documentStart, offsetBy: lines.starts[line]) else { return }
        if let range = NSTextRange(location: documentStart, end: location) { layout.ensureLayout(for: range) }
        guard let fragment = layout.textLayoutFragment(for: location) else { return }
        // TextKit 2 lays out one fragment per paragraph, so a line starts its fragment.
        textView.scroll(NSPoint(x: 0, y: fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// A VoiceOver announcement (011 FR-010).
    static func announce(_ text: String, in window: NSWindow?) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// ⌘W: the main menu's Close Tab closes the viewer.
    @objc func closeTab(_ sender: Any?) { closeRequested() }

    /// ⌘R: reload from disk.
    @objc func refresh(_ sender: Any?) { load() }

    /// ⌘L: Go to line.
    @objc func goToLineCommand(_ sender: Any?) {
        guard let window = view.window, mode == .text, let highlighter else { return }
        let alert = NSAlert()
        alert.messageText = L10n.tr("viewer.goToLine.title")
        alert.informativeText = L10n.tr("viewer.goToLine.prompt", L10n.number(highlighter.lineCount))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.setAccessibilityLabel(L10n.tr("viewer.goToLine.field"))
        field.toolTip = L10n.tr("tip.goToLine.field")
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.tr("viewer.goToLine.go"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        alert.setTips(L10n.tr("tip.goToLine.go"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn,
                      let line = Int(field.stringValue.trimmingCharacters(in: .whitespaces)),
                      let self, let highlighter = self.highlighter else { return }
                let text = self.textView.string as NSString
                let index = highlighter.lines.line(containing: highlighter.lines.goTo(line: line))
                let range = highlighter.lines.range(ofLine: index, in: text)
                self.textView.setSelectedRange(range)
                self.textView.scrollRangeToVisible(range)
                self.textView.showFindIndicator(for: range)
                self.view.window?.makeFirstResponder(self.textView)
            }
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleWrapCommand(_:)):
            menuItem.state = wrap ? .on : .off
            return mode != .media && loaded != nil
        case #selector(goToLineCommand(_:)):
            return mode == .text && highlighter != nil
        case #selector(toggleHexCommand(_:)):
            return loaded != nil && !(isEditor && canEdit)
        case #selector(saveFileCommand(_:)):
            return false
        case #selector(switchViewEditCommand(_:)):
            menuItem.title = fileViewMode.switchTitle
            return !switching && allowsSwitch
        default:
            return true
        }
    }
}
