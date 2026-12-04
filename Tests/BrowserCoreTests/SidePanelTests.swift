import Darwin
import Foundation
import Testing
@testable import BrowserCore

/// 013: panel modes, the settle gate, item / volume / system facts, Quick View decisions, the folder
/// sizer and the panel text. File tests work only in temporary folders they create.
@Suite struct SidePanelTests {
    // MARK: Helpers

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "SidePanelTests-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    // MARK: Modes

    @Test func toggleShowsOnTheOtherSide() {
        var modes = PanelModes()
        #expect(modes.toggle(.quickView, active: .left) == .shown(.right, .quickView))
        #expect(modes.kind(of: .right) == .quickView)
        #expect(modes.kind(of: .left) == nil)
        #expect(modes.fileSide(active: .left) == .left)
        // Even if asked from the panel's side, the file side is the list.
        #expect(modes.fileSide(active: .right) == .left)
    }

    @Test func sameKeyClosesOtherKeySwitches() {
        var modes = PanelModes()
        modes.toggle(.info, active: .right)
        #expect(modes.panelSide == .left)
        #expect(modes.toggle(.quickView, active: .right) == .switched(.left, .quickView))
        #expect(modes.kind(of: .left) == .quickView)
        // The panel had the keyboard: the key still acts on the same panel.
        #expect(modes.toggle(.quickView, active: .left) == .closed(.left))
        #expect(!modes.hasPanel)
        #expect(modes.fileSide(active: .right) == .right)
    }

    @Test func swapMovesThePanel() {
        var modes = PanelModes()
        modes.toggle(.info, active: .left)
        modes.swapSides()
        #expect(modes.kind(of: .left) == .info)
        #expect(modes.kind(of: .right) == nil)
        var none = PanelModes()
        none.swapSides()
        #expect(!none.hasPanel)
        #expect(Side.left.other == .right)
    }

    // MARK: Urgency and the settle gate

    @Test func urgencyTable() {
        let a = PanelKey(folder: "/x", item: "a", isParent: false)
        #expect(a.urgency(from: nil) == .now)
        #expect(a.urgency(from: a) == nil)
        #expect(PanelKey(folder: "/x", item: "b", isParent: false).urgency(from: a) == .settle)
        #expect(PanelKey(folder: "/x", item: nil, isParent: true).urgency(from: a) == .settle)
        #expect(PanelKey(folder: "/y", item: "a", isParent: false).urgency(from: a) == .now)
        #expect(PanelKey(folder: "/x", item: "a", isParent: false, reread: 1).urgency(from: a) == .now)
        #expect(PanelKey(folder: "/x", item: "a", isParent: false, selection: ["b"]).urgency(from: a) == .now)
        #expect(PanelKey(folder: "/x", item: nil, isParent: false, selection: ["b", "a"]).selection == ["a", "b"])
    }

    @MainActor @Test func nowFiresAtOnce() {
        let gate = SettleGate<Int>(delay: .milliseconds(50))
        var fired: [Int] = []
        gate.submit(1, urgency: .now) { fired.append($0) }
        #expect(fired == [1])
        #expect(!gate.isPending)
    }

    @MainActor @Test func burstSettlesOnce() async throws {
        // A held arrow key: a move every few ms; nothing fires until it stops, then the last key fires once.
        // Checked against the clock rather than assumed: on a busy machine (a full parallel `swift test`) the main
        // thread can stall for longer than the delay between two moves, and then the gate is right to fire the
        // key that was pending that long. What must never happen: a key firing before it was pending `delay`, a
        // key firing although the next move came within `delay`, or the last key not firing exactly once.
        let delay = Duration.milliseconds(600)
        let gate = SettleGate<Int>(delay: .milliseconds(600))
        let clock = ContinuousClock()
        var fired: [(key: Int, at: ContinuousClock.Instant)] = []
        var submitted: [Int: ContinuousClock.Instant] = [:]
        gate.submit(0, urgency: .now) { fired.append(($0, clock.now)) }
        for key in 1...8 {
            submitted[key] = clock.now
            gate.submit(key, urgency: .settle) { fired.append(($0, clock.now)) }
            try await Task.sleep(for: .milliseconds(5))
        }
        // Bounded wait for the last key (a hang fails here, not a slow machine).
        let end = clock.now + .seconds(20)
        while fired.last?.key != 8, clock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fired.first?.key == 0)
        #expect(fired.last?.key == 8, "the last key fired: \(fired.map(\.key))")
        #expect(fired.filter { $0.key == 8 }.count == 1)
        for (key, at) in fired.dropFirst() {
            let pending = at - submitted[key]!
            #expect(pending >= delay, "key \(key) fired after \(pending), before the delay")
            if key < 8, let next = submitted[key + 1] {
                #expect(next - submitted[key]! >= delay, "key \(key) fired although the next move came sooner")
            }
        }
        #expect(gate.fireCount == fired.count)
        #expect(!gate.isPending)
    }

    @MainActor @Test func returningToTheShownKeyCancels() async throws {
        let gate = SettleGate<Int>(delay: .milliseconds(40))
        var fired: [Int] = []
        gate.submit(1, urgency: .now) { fired.append($0) }
        gate.submit(2, urgency: .settle) { fired.append($0) }
        gate.submit(1, urgency: .settle) { fired.append($0) }
        #expect(!gate.isPending)
        try await Task.sleep(for: .milliseconds(120))
        #expect(fired == [1])
    }

    @MainActor @Test func resetDropsPendingAndForgets() async throws {
        let gate = SettleGate<Int>(delay: .milliseconds(30))
        var fired: [Int] = []
        gate.submit(1, urgency: .now) { fired.append($0) }
        gate.submit(2, urgency: .settle) { fired.append($0) }
        gate.reset()
        #expect(gate.lastFired == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fired == [1])
        // After a reset the same key fires again.
        gate.submit(1, urgency: .settle) { fired.append($0) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(fired == [1, 1])
    }

    @MainActor @Test func defaultDelayIsOneShort120ms() {
        #expect(SettleGate<Int>.cursorDelay == .milliseconds(120))
    }

    // MARK: Permissions and quarantine

    @Test func permissionText() {
        #expect(PermissionText.symbolic(mode: 0o644, typeChar: "-") == "-rw-r--r--")
        #expect(PermissionText.symbolic(mode: 0o755, typeChar: "d") == "drwxr-xr-x")
        #expect(PermissionText.symbolic(mode: 0o4755, typeChar: "-") == "-rwsr-xr-x")
        #expect(PermissionText.symbolic(mode: 0o2644, typeChar: "-") == "-rw-r-Sr--")
        #expect(PermissionText.symbolic(mode: 0o1777, typeChar: "d") == "drwxrwxrwt")
        #expect(PermissionText.symbolic(mode: 0o1776, typeChar: "d") == "drwxrwxrwT")
        #expect(PermissionText.octal(mode: 0o644) == "644")
        #expect(PermissionText.octal(mode: 0o7) == "007")
        #expect(PermissionText.octal(mode: 0o4755) == "4755")
    }

    @Test func quarantineParse() {
        let info = QuarantineInfo.parse("0083;5f5e1000;Safari;ABCD-1234")
        #expect(info?.flags == "0083")
        #expect(info?.agent == "Safari")
        #expect(info?.date == Date(timeIntervalSince1970: 0x5f5e1000))
        #expect(QuarantineInfo.parse("")?.flags == nil)
        #expect(QuarantineInfo.parse("0001")?.agent == nil)
    }

    // MARK: Item details on a temp folder

    @Test func fileDetails() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "notes.txt")
        try write("hello world", to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        var values = URLResourceValues()
        values.tagNames = ["Red", "Work"]
        var tagged = file
        try tagged.setResourceValues(values)
        let quarantine = "0083;5f5e1000;Safari;ABCD"
        #expect(setxattr(file.path, "com.apple.quarantine", quarantine, quarantine.utf8.count, 0, 0) == 0)

        let facts = ItemDetails.read(file, lastOpened: false)
        #expect(facts.exists)
        #expect(!facts.isFolderLike)
        #expect(facts.size == 11)
        #expect((facts.allocatedSize ?? 0) >= 0)
        #expect(facts.contentType == "public.plain-text")
        #expect(facts.kindDescription?.isEmpty == false)
        #expect(facts.permissions == "-rw-r-----")
        #expect(facts.owner == NSUserName())
        #expect(facts.tags.sorted() == ["Red", "Work"])
        #expect(facts.quarantine?.agent == "Safari")
        #expect(facts.attributes.contains { $0.name == "com.apple.quarantine" && $0.size == quarantine.utf8.count })
        #expect(facts.created != nil && facts.modified != nil)

        let section = PanelText.item(facts, size: nil, timeZone: TimeZone(identifier: "UTC")!)
        let labels = section.rows.map(\.label)
        #expect(labels.contains("Size") && labels.contains("Permissions") && labels.contains("Tags"))
        #expect(section.rows.first { $0.label == "Permissions" }?.value == "-rw-r----- (640)")
        #expect(section.rows.first { $0.label == "Quarantine" }?.value == "Downloaded by Safari on 2020-09-13 12:26")
    }

    @Test func folderDetailsCountDirectChildrenOnly() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sub = folder.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub.appending(path: "deep"), withIntermediateDirectories: true)
        try write("x", to: sub.appending(path: "a.txt"))
        try write("x", to: sub.appending(path: ".hidden"))
        try write("x", to: sub.appending(path: "deep/b.txt"))
        let facts = ItemDetails.read(sub, lastOpened: false)
        #expect(facts.isFolderLike)
        #expect(facts.size == nil)
        #expect(facts.counts == FolderCounts(files: 2, folders: 1, hidden: 1))
        #expect(facts.typeChar == "d")
        let section = PanelText.item(facts, size: .notCalculated)
        #expect(section.rows.first { $0.label == "Contents" }?.value == "2 files, 1 folder (1 hidden)")
        #expect(section.rows.first { $0.label == "Total size" }?.value == "Not calculated (⌥F3)")
    }

    @Test func symlinkAndBrokenLink() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "t.txt")
        try write("abc", to: target)
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        let broken = folder.appending(path: "broken")
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nowhere/at/all")

        let linkFacts = ItemDetails.read(link, lastOpened: false)
        #expect(linkFacts.isSymlink)
        #expect(linkFacts.linkTarget == target.path)
        #expect(linkFacts.linkTargetExists == true)
        #expect(linkFacts.typeChar == "l")
        #expect(PanelText.item(linkFacts, size: nil).rows.first { $0.label == "Points to" }?.value == target.path)

        let brokenFacts = ItemDetails.read(broken, lastOpened: false)
        #expect(brokenFacts.exists)
        #expect(brokenFacts.linkTargetExists == false)
        #expect(PanelText.item(brokenFacts, size: nil).rows.first { $0.label == "Points to" }?.value == "/nowhere/at/all (missing)")
        #expect(PanelText.item(brokenFacts, size: nil).rows.first { $0.label == "Kind" }?.value == "Broken symbolic link")
    }

    @Test func packageVersionAndMissingItem() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appending(path: "Demo.app/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "1.2.3"],
                                                       format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Info.plist"))
        let facts = ItemDetails.read(folder.appending(path: "Demo.app"), lastOpened: false)
        #expect(facts.isPackage)
        #expect(facts.bundleVersion == "1.2.3")

        let gone = ItemDetails.read(folder.appending(path: "nope"), lastOpened: false)
        #expect(!gone.exists)
        #expect(gone.error == "No longer there")
        #expect(PanelText.item(gone, size: nil).rows.map(\.label) == ["Name", "State"])
    }

    @Test func whereFromsAreReadAsText() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "dl.zip")
        try write("PK", to: file)
        let data = try PropertyListSerialization.data(fromPropertyList: ["https://example.invalid/dl.zip", ""],
                                                      format: .binary, options: 0)
        let result = data.withUnsafeBytes {
            setxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, data.count, 0, 0)
        }
        #expect(result == 0)
        let facts = ItemDetails.read(file, lastOpened: false)
        #expect(facts.whereFrom == ["https://example.invalid/dl.zip"])
    }

    // MARK: Info facts

    @Test func volumeOfTempFolder() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let facts = try #require(VolumeFacts.read(folder))
        #expect((facts.total ?? 0) > 0)
        #expect((facts.free ?? -1) >= 0)
        #expect(facts.mountPoint != nil)
        #expect(facts.format?.isEmpty == false)
        let section = PanelText.disk(facts)
        #expect(section.rows.contains { $0.label == "Total" })
        #expect(section.rows.contains { $0.label == "Used" })
    }

    @Test func diskSectionText() {
        var facts = VolumeFacts()
        facts.name = "Macintosh HD"
        facts.format = "APFS"
        facts.total = 1_000_000_000_000
        facts.free = 250_000_000_000
        facts.available = 300_000_000_000
        facts.isInternal = true
        facts.uuid = "U-1"
        let rows = PanelText.disk(facts).rows
        #expect(rows.first { $0.label == "Used" }?.value == "75%")
        #expect(rows.first { $0.label == "Available" }?.value == "300.00 GB (with purgeable space)")
        #expect(rows.first { $0.label == "Type" }?.value == "Internal")
        #expect(PanelText.disk(nil).rows.first?.value == "Unknown")
    }

    @Test func systemFacts() {
        let facts = SystemFacts.read(computerName: "Test Mac")
        #expect(facts.memoryTotal > 0)
        #expect(facts.memoryUsed.map { $0 > 0 && $0 <= facts.memoryTotal } == true)
        #expect(facts.osVersion.hasPrefix("macOS "))
        #expect(facts.userName == NSUserName())
        let rows = PanelText.system(facts).rows
        #expect(rows.first?.value == "Test Mac")
        #expect(rows.contains { $0.label == "Memory" && $0.value.contains("used") })
        let noName = PanelText.system(SystemFacts(computerName: nil, userFullName: "a", userName: "a", osVersion: "macOS 26",
                                                  memoryTotal: 1000, memoryUsed: nil))
        #expect(noName.rows.map(\.label) == ["User", "System", "Memory"])
        #expect(noName.rows[0].value == "a")
    }

    @Test func descriptionPickOrder() {
        #expect(DescriptionFile.pick(names: ["a.txt", "Descript.ion", "README.md", "readme.rst"]) == "README.md")
        #expect(DescriptionFile.pick(names: ["ReadMe.rst", "ReadMe.adoc"]) == "ReadMe.adoc")
        #expect(DescriptionFile.pick(names: ["README", "README.md"]) == "README")
        #expect(DescriptionFile.pick(names: ["file_id.diz", "DirInfo"]) == "file_id.diz")
        #expect(DescriptionFile.pick(names: ["descript.ion"]) == "descript.ion")
        #expect(DescriptionFile.pick(names: ["readme-not", "x"]) == nil)
    }

    @Test func descriptionReadIsLimited() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "README.md")
        try write(String(repeating: "a", count: 5000), to: file)
        let read = try #require(DescriptionFile.read(file))
        #expect(read.text.count == DescriptionFile.limit)
        #expect(read.truncated)
    }

    // MARK: Quick View

    @Test func quickViewTargets() {
        let folder = URL(filePath: "/x/", directoryHint: .isDirectory)
        func row(_ kind: EntryKind) -> Row {
            .entry(Entry(url: folder.appending(path: "e"), name: "e", kind: kind, size: 1, modified: nil, isHidden: false))
        }
        #expect(QuickViewTarget.decide(row: nil) == .nothing)
        #expect(QuickViewTarget.decide(row: .parent(folder)) == .parent)
        #expect(QuickViewTarget.decide(row: row(.package)) == .folder(folder.appending(path: "e")))
        #expect(QuickViewTarget.decide(row: row(.linkToFolder)) == .folder(folder.appending(path: "e")))
        #expect(QuickViewTarget.decide(row: row(.brokenLink)) == .brokenLink(folder.appending(path: "e")))
        #expect(QuickViewTarget.decide(row: row(.linkToFile)) == .file(folder.appending(path: "e")))
    }

    @Test func quickViewTextIsLimitedAndColoredLanguage() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "big.swift")
        try write(String(repeating: "let x = 1\n", count: 10_000), to: file)
        let head = try FileHead.read(file, limit: QuickViewLimits.textBytes)
        #expect(head.data.count == QuickViewLimits.textBytes)
        guard case .text(let decoded, let language, let truncated) = QuickViewContent.make(head: head, fileName: "big.swift") else {
            Issue.record("expected text")
            return
        }
        #expect(truncated)
        #expect(language == .swift)
        #expect(decoded.encoding == .utf8)
        let header = PanelText.quickViewHeader(name: "big.swift", totalSize: head.totalSize,
                                               content: .text(decoded, language: language, truncated: truncated))
        #expect(header == "big.swift · 100.00 kB · UTF-8 · Swift · first 65.54 kB of 100.00 kB")
    }

    @Test func quickViewBinaryIsHexOfFirst4K() {
        let bytes = Data([0x00, 0x01, 0x02] + [UInt8](repeating: 0x41, count: 10_000))
        let content = QuickViewContent.make(head: FileHead(data: bytes, totalSize: 20_000), fileName: "x.bin")
        guard case .hex(let text, let shown) = content else {
            Issue.record("expected hex")
            return
        }
        #expect(shown == QuickViewLimits.hexBytes)
        #expect(text.split(separator: "\n").count == QuickViewLimits.hexBytes / 16)
        #expect(PanelText.quickViewHeader(name: "x.bin", totalSize: 20_000, content: content) == "x.bin · 20.00 kB · Hex · first 4.10 kB")
    }

    @Test func quickViewMedia() {
        let png = FileHead(data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), totalSize: 8)
        #expect(QuickViewContent.make(head: png, fileName: "a.png") == .media(.image))
        let pdf = FileHead(data: Data("%PDF-1.7".utf8), totalSize: 8)
        #expect(QuickViewContent.make(head: pdf, fileName: "a") == .media(.pdf))
        #expect(PanelText.brokenLink(target: "/nowhere") == "Broken link → /nowhere")
    }

    // MARK: Folder sizer

    @Test func sizerCountsWithoutFollowingLinks() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appending(path: "root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "a/b"), withIntermediateDirectories: true)
        try write("12345", to: root.appending(path: "a/one"))
        try write("123", to: root.appending(path: "a/b/.two"))
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try write(String(repeating: "z", count: 1000), to: outside.appending(path: "big"))
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "link").path, withDestinationPath: outside.path)

        let size = try #require(FolderSizer.measure([root], cancel: SizeCancel()))
        // a, a/b; one, .two, link (as a file, not followed).
        #expect(size.folders == 2)
        #expect(size.files == 3)
        #expect(size.bytes >= 8 && size.bytes < 1000)
        #expect(size.unreadable == 0)

        // A top-level file counts as a file.
        let mixed = try #require(FolderSizer.measure([root, outside.appending(path: "big")], cancel: SizeCancel()))
        #expect(mixed.files == 4)
        #expect(mixed.bytes >= 1008)
    }

    @Test func sizerCancelReturnsNil() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<50 { try write("x", to: folder.appending(path: "f\(index)")) }
        let cancel = SizeCancel()
        var reports = 0
        let result = FolderSizer.measure([folder], cancel: cancel, progressEvery: 10) { _ in
            reports += 1
            cancel.cancel()
        }
        #expect(result == nil)
        #expect(reports == 1)
        let early = SizeCancel()
        early.cancel()
        #expect(FolderSizer.measure([folder], cancel: early) == nil)
    }

    @Test func sizerCountsUnreadableFolders() throws {
        let folder = try tempFolder()
        let locked = folder.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try write("x", to: locked.appending(path: "inside"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let size = try #require(FolderSizer.measure([folder], cancel: SizeCancel()))
        #expect(size.folders == 1)
        #expect(size.unreadable == 1)
        #expect(PanelText.sizeLine(.done(size, Date(timeIntervalSince1970: 0)), timeZone: TimeZone(identifier: "UTC")!)
            == "0 bytes, 0 bytes on disk in 0 files, 1 folder; 1 folder could not be read (at 00:00)")
    }

    // MARK: Text

    @Test func sizeAndCountText() {
        #expect(PanelText.bytes(999) == "999 bytes")
        #expect(PanelText.bytes(12_345_678) == "12.35 MB (12,345,678 bytes)")
        #expect(PanelText.counts(FolderCounts(files: 1, folders: 2)) == "1 file, 2 folders")
        #expect(PanelText.sizeLine(.calculating(FolderSize(files: 12_000, folders: 345))) == "Calculating… 12,345 items (Esc stops)")
        #expect(PanelText.sizeLine(.cancelled) == "Stopped (⌥F3 calculates)")
        #expect(PanelText.sizeAnnouncement(.cancelled) == "Size calculation stopped")
        #expect(PanelText.sizeAnnouncement(.done(FolderSize(bytes: 2000), Date())) == "Size calculated: 2.00 kB")
        #expect(PanelText.sizeAnnouncement(.notCalculated) == nil)
    }

    @Test func folderAndSelectionSections() {
        let summary = SelectionSummary(selectedFiles: 2, totalFiles: 10, selectedDirs: 1, totalDirs: 3,
                                       selectedBytes: 12_300, totalBytes: 99_000)
        let folder = PanelText.folder(path: "/x", summary: summary)
        #expect(folder.rows.map(\.value) == ["/x", "10 files, 3 folders", "99.00 kB"])
        #expect(PanelText.folder(path: "/x", summary: SelectionSummary()).rows.last?.value == "Empty folder")
        #expect(PanelText.folder(path: nil, summary: summary).rows.first?.value == "No folder")
        let selection = PanelText.selection(summary, size: nil)
        #expect(selection?.rows.map(\.value) == ["2 files, 1 folder", "12.30 kB (12,300 bytes)"])
        #expect(PanelText.selection(SelectionSummary(totalFiles: 3), size: nil) == nil)
        #expect(PanelText.plain([PanelSection("T", [PanelRow("a", "b")])]) == "T\na: b")
    }

    @Test func titlesAndAnnouncements() {
        #expect(PanelText.title(.info) == "Info")
        #expect(PanelText.menuTitle(.quickView) == "Quick View Panel")
        #expect(PanelText.groupLabel(.quickView, side: .left) == "Quick view panel, left")
        #expect(PanelText.announcement(.shown(.right, .info)) == "Info panel on the right")
        #expect(PanelText.announcement(.switched(.left, .quickView)) == "Quick view panel on the left")
        #expect(PanelText.announcement(.closed(.right)) == "File list on the right")
    }

    @Test func folderMenuHasPanelItems() {
        let rows = ContextMenus.folderMenu()
        #expect(rows.suffix(2) == [.item(.infoPanel), .item(.quickViewPanel)])
        #expect(MenuItem.infoPanel.shortcutHint(in: .folder) == Shortcut.infoPanel)
        #expect(Shortcut.infoPanel.control && !Shortcut.infoPanel.command)
        #expect(Shortcut.calculateSize == Shortcut(.f3, option: true))
        #expect(!MenuTargets.applies(.quickViewPanel, to: .file))
    }
}

/// 013 regression: the divider stays put when a side becomes a panel (user report: "the moment i
/// enable quick view the tab collapses").
@Suite struct PaneSplitTests {
    @Test func startsAtHalf() {
        let split = PaneSplit()
        #expect(split.fraction == 0.5)
        #expect(split.leftWidth(total: 1101, divider: 1) == 550)
    }

    @Test func layoutNeverMovesTheDivider() {
        var split = PaneSplit()
        // The collapse seen on screen: a layout pass squeezed the panel side to 90 pt.
        let changed1 = split.leftWidthChanged(to: 90, total: 1101, divider: 1, cause: .layout)
        #expect(!changed1)
        let changed2 = split.leftWidthChanged(to: 1009, total: 1101, divider: 1, cause: .layout)
        #expect(!changed2)
        #expect(split.fraction == 0.5)
        // A window resize keeps the share.
        #expect(split.leftWidth(total: 1601, divider: 1) == 800)
    }

    @Test func dragMovesItWithinLimits() {
        var split = PaneSplit()
        let changed3 = split.leftWidthChanged(to: 300, total: 1001, divider: 1, cause: .dividerDrag)
        #expect(changed3)
        #expect(split.fraction == 0.3)
        let changed4 = split.leftWidthChanged(to: 300, total: 1001, divider: 1, cause: .dividerDrag)
        #expect(!changed4)
        split.leftWidthChanged(to: 10, total: 1001, divider: 1, cause: .dividerDrag)
        #expect(split.leftWidth(total: 1001, divider: 1) == PaneSplit.minimumSide)
        split.leftWidthChanged(to: 990, total: 1001, divider: 1, cause: .dividerDrag)
        #expect(split.leftWidth(total: 1001, divider: 1) == 1000 - PaneSplit.minimumSide)
        // Too narrow to split: nothing recorded.
        let changed5 = split.leftWidthChanged(to: 100, total: 200, divider: 1, cause: .dividerDrag)
        #expect(!changed5)
    }
}
