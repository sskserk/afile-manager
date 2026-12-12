import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// 048: editing network places in a whole window, on a `SimulatedNetwork`: no real host, no Bonjour, no SMB.
@MainActor
@Suite(.serialized) struct NetworkEditTests {
    @MainActor struct Rig {
        let app: AppRig
        let pane: PaneViewController
        let list: NetworkListView
        let network: SimulatedNetwork
        var places: SavedPlaces { list.book!.places }
        var names: [String] { list.browser.rows.dropLast(list.browser.level == .computers ? 1 : 0).map(\.name) }

        func select(_ name: String) {
            let index = list.browser.rows.firstIndex { $0.name == name }
            #expect(index != nil, "\(name) in \(list.browser.rows.map(\.name))")
            if let index { list.moveCursor(to: index) }
        }

        func close() { app.close() }
    }

    static let computers: [SimulatedNetwork.Computer] = [
        .init(name: "NAS", host: "nas.local", port: 1445,
              shares: ["media": .init(), "public": .init(), "private": .init(guests: false, users: ["anna"])]),
        .init(name: "Studio", host: "studio.local", shares: ["work": .init()]),
        .init(name: "Backup", host: "backup.lan", shares: ["dumps": .init()], announced: false),
    ]

    /// A window whose both panes are on the simulated network; `show`: its left pane lists the computers found.
    func rig(state: URL? = nil, show: Bool = true) async throws -> Rig {
        let app = try AppRig(state: state)
        let pane = app.controller.left
        let network = SimulatedNetwork(Self.computers, folder: app.folder)
        network.attach(pane.networkList)
        network.attach(app.controller.right.networkList)
        #expect(await app.wait(20) { pane.model.folder != nil })
        let rig = Rig(app: app, pane: pane, list: pane.networkList, network: network)
        if show {
            pane.showNetwork()
            #expect(await app.wait(20) { rig.names.contains("NAS") })
        }
        return rig
    }

    /// Opens the form with F4 or the given key, fills it and presses Save.
    func edit(_ r: Rig, _ key: NetworkKey = .edit, _ fill: (NetworkFormPopover) -> Void) throws {
        r.list.performEditKey(key)
        let form = try #require(r.list.formPopover)
        fill(form)
        form.read()
        form.saveButton.performClick(nil)
    }

    func openShares(_ r: Rig, of name: String) async {
        r.select(name)
        r.list.perform(.open)
        #expect(await r.app.wait(20) { r.list.browser.level != .computers })
    }

    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                      isARepeat: false, keyCode: code))
    }

    // MARK: Cost (FR-060)

    @Test func launchReadsNothingAndAsksNothing() async throws {
        let r = try await rig(show: false)
        defer { r.close() }
        #expect(r.list.book?.isLoaded == false)
        #expect(r.network.isUntouched)
        _ = r.pane.locationMenu() // reads the records, asks the network nothing
        #expect(r.list.book?.isLoaded == true && r.network.isUntouched)
    }

    // MARK: Computers (US1, US3)

    @Test func anEditedComputerIsUsedAsTheUserSetIt() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        try edit(r) { form in
            form.nameField.stringValue = "Office"
            form.hostField.stringValue = "studio.local" // where it "moved"
            form.portField.stringValue = ""
        }
        #expect(r.list.formPopover == nil)
        #expect(r.names == ["Office", "Studio"])
        #expect(r.list.browser.cursorRow?.state == NetworkText.edited)
        #expect(r.network.mounts.isEmpty && r.network.listings.isEmpty) // Save contacts nobody
        await openShares(r, of: "Office")
        #expect(r.network.lookUps.count <= 1) // at most the form's own; the address is known
        #expect(r.network.listings == ["smb://studio.local"])
        #expect(r.names == ["..", "work"])
        #expect(r.app.controller.right.networkList.book === r.list.book) // one set for both panes
    }

    @Test func theFormStartsWithRealValuesLookedUpOnce() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.performEditKey(.edit)
        let form = try #require(r.list.formPopover)
        #expect(form.nameField.stringValue == "NAS")
        #expect(await r.app.wait(20) { form.hostField.stringValue == "nas.local" })
        #expect(form.portField.stringValue == "1445" && r.network.lookUps == ["NAS"])
        // The whole title fits (it was cut off in the button row).
        form.popover.contentViewController?.view.layoutSubtreeIfNeeded()
        #expect(form.useFoundButton.frame.width >= form.useFoundButton.intrinsicContentSize.width)
        form.saveButton.performClick(nil)
        #expect(r.places.computers.isEmpty) // nothing changed, nothing saved
    }

    @Test func aWrongValueKeepsTheFormOpen() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        try edit(r) { $0.portField.stringValue = "99999" }
        let form = try #require(r.list.formPopover)
        #expect(!form.saveButton.isEnabled && form.problemLabel.stringValue == NetworkText.problem(.port))
        // The list changing underneath doesn't throw the edit away (FR-033).
        r.network.change("Studio") { $0.announced = false }
        r.list.moveCursor(to: 1)
        #expect(r.list.formPopover === form)
        form.cancelButton.performClick(nil)
        #expect(r.list.formPopover == nil && r.places.computers.isEmpty)
    }

    @Test func anAddedComputerStaysAndOpensWithoutBeingFound() async throws {
        let r = try await rig()
        defer { r.close() }
        try edit(r, .add) { form in
            #expect(!form.saveButton.isEnabled && form.problemLabel.isHidden) // nothing typed yet: no complaint
            form.hostField.stringValue = "backup.lan"
        }
        #expect(r.names == ["backup.lan", "NAS", "Studio"])
        #expect(r.list.browser.cursorRow?.name == "backup.lan" && r.list.browser.cursorRow?.state == NetworkText.saved)
        // It is there in the next window too.
        let again = SavedPlacesBook(folder: r.app.state)
        #expect(again.places == r.places && again.places.computers.first?.host == "backup.lan")
        await openShares(r, of: "backup.lan")
        #expect(r.network.lookUps.isEmpty && r.names == ["..", "dumps"])
    }

    @Test func useFoundValuesUndoesTheAddress() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        try edit(r) { $0.hostField.stringValue = "wrong.lan" }
        #expect(r.places.computers.count == 1)
        try edit(r) { $0.useFoundButton.performClick(nil) }
        #expect(r.places.computers.isEmpty)
        await openShares(r, of: "NAS")
        #expect(r.network.listings == ["smb://nas.local:1445"])
    }

    // MARK: Shares (US2)

    @Test func aShareOpensAsItsSettingsSay() async throws {
        let r = try await rig()
        defer { r.close() }
        await openShares(r, of: "NAS")
        r.select("private")
        try edit(r) { form in
            form.nameField.stringValue = "Mine"
            form.connectPopUp.selectItem(at: 2)
            form.userField.stringValue = "anna"
            form.readOnlyBox.state = .on
        }
        #expect(r.list.browser.cursorRow?.name == "Mine")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        // macOS's sign-in at once, with the name, read-only: no guest try first.
        #expect(r.network.mounts == [.init(address: "smb://anna@nas.local:1445/private", guest: false, signIn: true, readOnly: true)])
        #expect(await r.app.wait(20) { r.pane.model.folder?.lastPathComponent == "private" })
    }

    @Test func anUneditedShareStillOpensAsAGuest() async throws {
        let r = try await rig()
        defer { r.close() }
        await openShares(r, of: "NAS")
        r.select("media")
        r.list.perform(.open)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(r.network.mounts == [.init(address: "smb://nas.local:1445/media", guest: true, signIn: false, readOnly: false)])
        #expect(r.places.computers.isEmpty) // using a place saves nothing
    }

    @Test func aRefusedGuestKeepsReadOnlyInTheSignIn() async throws {
        let r = try await rig()
        defer { r.close() }
        await openShares(r, of: "NAS")
        r.select("private")
        try edit(r) { $0.readOnlyBox.state = .on }
        r.list.perform(.open)
        #expect(await r.app.wait(20) { !r.pane.showsNetwork })
        #expect(r.network.mounts.map(\.signIn) == [false, true])
        #expect(r.network.mounts.map(\.readOnly) == [true, true])
    }

    @Test func aMountedShareSaysWhenChangesApply() async throws {
        let r = try await rig()
        defer { r.close() }
        await openShares(r, of: "NAS")
        r.select("media")
        r.list.perform(.open)
        // The share's folder has landed (a folder landing closes the list).
        #expect(await r.app.wait(20) { r.pane.model.folder?.lastPathComponent == "media" })
        r.pane.showNetwork()
        #expect(await r.app.wait(20) { r.names.contains("NAS") })
        await openShares(r, of: "NAS")
        r.select("media")
        r.list.performEditKey(.edit)
        #expect(r.list.formPopover?.form.isMounted == true)
        r.list.formPopover?.cancelButton.performClick(nil)
        // ⌘E on the computer ejects what it has mounted (FR-045).
        r.list.perform(.up)
        #expect(r.list.browser.cursorRow?.state == NetworkText.mountedCount(1))
        r.network.busyShares = ["media"]
        r.list.perform(.eject)
        #expect(await r.app.wait(20) { r.pane.model.notice == NetworkText.ejectFailed("media") })
        r.network.busyShares = []
        r.list.perform(.eject)
        #expect(await r.app.wait(20) { r.network.ejected == ["media"] && r.list.browser.cursorRow?.state == "" })
    }

    // MARK: Actions (US4)

    @Test func renameInPlace() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.table.keyDown(with: try key(97)) // F6
        let field = try #require(r.list.renameField)
        #expect(field.stringValue == "NAS")
        field.stringValue = "Zeta"
        r.network.change("Studio") { $0.announced = false } // rows move meanwhile
        #expect(r.list.renameField === field)
        r.list.endRename(commit: true)
        #expect(r.names == ["Zeta"] && field.superview == nil)
        // Esc keeps the name; an empty one goes back to the computer's own.
        r.list.performEditKey(.rename)
        r.list.renameField?.stringValue = "No"
        r.list.endRename(commit: false)
        #expect(r.names == ["Zeta"])
        r.list.performEditKey(.rename)
        r.list.renameField?.stringValue = ""
        r.list.endRename(commit: true)
        #expect(r.names == ["NAS"] && r.places.computers.isEmpty)
    }

    @Test func duplicateLooksUpAFoundComputerAndOpensTheForm() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.performEditKey(.duplicate)
        #expect(await r.app.wait(20) { r.list.formPopover != nil })
        #expect(r.network.lookUps == ["NAS"])
        let copy = try #require(r.places.computers.first)
        #expect(copy.isAdded && copy.name == "NAS copy" && copy.host == "nas.local" && copy.port == 1445)
        #expect(r.names == ["NAS", "NAS copy", "Studio"] && r.list.browser.cursorRow?.name == "NAS copy")
    }

    @Test func removeAndForgetAskFirst() async throws {
        let r = try await rig()
        defer { r.close() }
        var asked: [String] = []
        var answer = false
        r.list.ask = { title, _, _, done in
            asked.append(title)
            done(answer)
        }
        try edit(r, .add) { $0.hostField.stringValue = "backup.lan" }
        r.list.performEditKey(.remove)
        #expect(asked == [NetworkText.removeTitle("backup.lan")] && r.places.computers.count == 1) // answered no
        answer = true
        r.list.performEditKey(.remove)
        #expect(r.places.computers.isEmpty && r.names == ["NAS", "Studio"])
        r.select("NAS")
        try edit(r) { $0.nameField.stringValue = "Office" }
        r.list.performEditKey(.forget)
        #expect(asked.last == NetworkText.forgetTitle("Office") && r.names == ["NAS", "Studio"])
        #expect(r.network.ejected.isEmpty && r.network.mounts.isEmpty) // FR-044
    }

    @Test func everyRowCanBeRemoved() async throws {
        let r = try await rig()
        defer { r.close() }
        var texts: [String] = []
        r.list.ask = { _, text, _, done in
            texts.append(text)
            done(true)
        }
        // A found computer the user edited: gone, its changes too, and it stays gone.
        r.select("NAS")
        try edit(r) { $0.nameField.stringValue = "Office" }
        r.list.performEditKey(.remove)
        #expect(r.names == ["Studio"] && texts == [NetworkText.removeFoundText])
        #expect(r.places.computers.count == 1 && r.places.computers[0].hidden && !r.places.computers[0].isEdited)
        r.list.perform(.close)
        r.pane.showNetwork()
        #expect(await r.app.wait(20) { r.names == ["Studio"] })
        // A share.
        await openShares(r, of: "Studio")
        r.select("work")
        r.list.performEditKey(.remove)
        #expect(r.names == [".."] && texts.count == 2)
        #expect(r.network.ejected.isEmpty)
    }

    @Test func hideAndShowHidden() async throws {
        let r = try await rig()
        defer { r.close() }
        r.list.ask = { _, _, _, done in done(true) }
        r.select("NAS")
        r.list.table.keyDown(with: try key(100)) // F8
        #expect(r.names == ["Studio"] && r.list.statusLine.contains(NetworkText.hiddenCount(1)))
        r.list.perform(.toggleShowHidden)
        #expect(r.names == ["NAS", "Studio"])
        r.select("NAS")
        r.list.perform(.toggleHidden)
        #expect(r.places.computers.isEmpty && !r.list.browser.rows[0].isHidden)
        // Showing hidden rows isn't kept.
        r.list.performEditKey(.remove)
        r.list.perform(.close)
        r.pane.showNetwork()
        #expect(await r.app.wait(20) { !r.names.isEmpty })
        #expect(r.names == ["Studio"])
    }

    @Test func theMenuFitsTheRow() async throws {
        let r = try await rig()
        defer { r.close() }
        func titles() -> [String] {
            let menu = NSMenu()
            r.list.fillRowMenu(menu)
            return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        r.select("NAS")
        #expect(titles() == [L10n.tr("common.open"), NetworkText.propertiesMenu, NetworkText.editMenu, L10n.tr("common.rename"),
                             NetworkText.duplicateMenu, NetworkText.copyAddress, NetworkText.pinMenu, NetworkText.removeMenu,
                             NetworkText.addMenu, NetworkText.connectToServer])
        try edit(r) { $0.nameField.stringValue = "Office" }
        #expect(titles().contains(NetworkText.forgetMenu) && titles().contains(NetworkText.removeMenu))
        await openShares(r, of: "Office")
        #expect(!titles().contains(NetworkText.duplicateMenu) && titles().contains(NetworkText.pinMenu))
        r.list.moveCursor(to: 0) // ..
        #expect(titles() == [L10n.tr("common.open"), NetworkText.addMenu, NetworkText.connectToServer])
    }

    /// Wherever F8 does something, the right-click menu says so, with the key.
    @Test func theMenuOffersRemoveWithF8WhereverF8Works() async throws {
        let r = try await rig()
        defer { r.close() }
        func check() {
            let menu = NSMenu()
            for index in r.list.browser.rows.indices {
                r.list.moveCursor(to: index)
                menu.removeAllItems()
                r.list.fillRowMenu(menu)
                let item = menu.items.first { $0.title == NetworkText.removeMenu }
                let works = r.list.browser.availableKeys.contains(.remove)
                #expect((item != nil) == works, "\(r.list.browser.rows[index].name)")
                if let item {
                    #expect(item.isEnabled && item.keyEquivalentModifierMask.isEmpty)
                    #expect(item.keyEquivalent == String(UnicodeScalar(UInt32(NSF8FunctionKey))!))
                }
            }
        }
        try edit(r, .add) { $0.hostField.stringValue = "backup.lan" } // added
        r.select("NAS")
        try edit(r) { $0.nameField.stringValue = "Office" } // found and edited; Studio: found
        check()
        await openShares(r, of: "Office")
        check()
    }

    @Test func thePencilTurnsTheFactsIntoTheFormAndBack() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.showProperties()
        let facts = try #require(r.list.propertiesPopover)
        #expect(await r.app.wait(20) { facts.properties.address != nil })
        facts.editPressed(nil)
        let form = try #require(r.list.formPopover)
        #expect(r.list.propertiesPopover == nil)
        #expect(form.nameField.stringValue == "NAS" && form.hostField.stringValue == "nas.local"
                && form.portField.stringValue == "1445")
        form.nameField.stringValue = "Office"
        form.read()
        form.saveButton.performClick(nil)
        #expect(r.list.formPopover == nil && r.list.propertiesPopover?.properties.title == "Office")
    }

    @Test func theKeyBarRunsTheListsKeys() async throws {
        let r = try await rig()
        defer { r.close() }
        r.pane.activate()
        r.select("NAS")
        let cell = NSButton()
        cell.tag = try #require(NetworkKey.allCases.firstIndex(of: .edit))
        r.app.controller.networkKeyCommand(cell)
        #expect(r.list.formPopover != nil)
        r.list.perform(.close)
        #expect(r.list.formPopover == nil) // the list left: so did its form
    }

    // MARK: Pins (US5, FR-051)

    func pin(_ r: Rig) throws -> NSMenuItem {
        try #require(r.pane.locationMenu().items.first {
            if case .networkPin? = ($0.representedObject as? LocationPick)?.row.kind { true } else { false }
        })
    }

    @Test func aPinnedComputerOpensWithoutASearch() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.perform(.togglePin)
        r.list.perform(.close)
        let searches = r.network.searches
        let item = try pin(r)
        #expect(item.title == "NAS")
        _ = item.target?.perform(item.action, with: item)
        #expect(await r.app.wait(20) { r.names.first == ".." })
        #expect(r.network.searches == searches && !r.network.isSearching && r.list.discoveryWaits)
        // Back at the computers: now they are searched for.
        r.list.perform(.up)
        #expect(r.network.isSearching && !r.list.discoveryWaits)
        #expect(await r.app.wait(20) { r.names == ["NAS", "Studio"] })
    }

    @Test func aPinnedComputerThatIsOffFallsBackToTheSearch() async throws {
        let r = try await rig()
        defer { r.close() }
        r.select("NAS")
        r.list.perform(.togglePin)
        r.list.perform(.close)
        r.network.change("NAS") { $0.online = false }
        let item = try pin(r)
        _ = item.target?.perform(item.action, with: item)
        #expect(await r.app.wait(20) { r.pane.model.notice == NetworkText.unreachable("NAS") })
        #expect(await r.app.wait(20) { r.network.isSearching })
    }

    @Test func aPinnedShareMountsAndOpensInTheTab() async throws {
        let r = try await rig()
        defer { r.close() }
        await openShares(r, of: "NAS")
        r.select("media")
        r.list.perform(.togglePin)
        r.list.perform(.close)
        let searches = r.network.searches
        let item = try pin(r)
        #expect(item.title == NetworkText.pinnedShare("media", computer: "NAS"))
        _ = item.target?.perform(item.action, with: item)
        #expect(await r.app.wait(20) { r.pane.model.folder?.lastPathComponent == "media" })
        #expect(r.network.mounts.count == 1 && r.network.searches == searches && !r.pane.showsNetwork)
        // Mounted already: it opens again without another mount.
        r.pane.model.open(folder: r.app.start)
        #expect(await r.app.wait(20) { r.pane.model.folder?.lastPathComponent == "start" })
        _ = item.target?.perform(item.action, with: item)
        #expect(await r.app.wait(20) { r.pane.model.folder?.lastPathComponent == "media" })
        #expect(r.network.mounts.count == 1)
    }

    // MARK: Bounds and failures (FR-002, FR-004)

    @Test func aFullListIsANotice() async throws {
        let r = try await rig()
        defer { r.close() }
        r.list.book?.change { places in
            for index in 0..<SavedPlaces.maxComputers { places.add(SavedComputer(host: "h\(index).lan")) }
            return true
        }
        try edit(r, .add) { $0.hostField.stringValue = "one-more.lan" }
        #expect(r.pane.model.notice == NetworkText.full)
        #expect(r.list.formPopover != nil) // nothing typed is lost
    }
}
