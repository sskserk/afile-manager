import Foundation
import Testing
@testable import BrowserCore

/// 048: the saved network places, the edit form and the list's rows and keys as data. Offline: no host is contacted.
@Suite struct SavedPlacesTests {
    let nas = NetworkService(name: "NAS", kind: .smb)
    let studio = NetworkService(name: "Studio", kind: .smb)
    let nasPlace = NetworkEndpoint(host: "nas.local", port: 1445, kind: .smb)
    var found: NetworkComputer { NetworkComputer(name: "NAS", kinds: [.smb]) }

    /// `computer` edited with the form, as Save does.
    func edited(_ computer: NetworkComputer, in places: SavedPlaces = SavedPlaces(), found: NetworkEndpoint? = nil,
                _ body: (inout NetworkEditForm) -> Void) -> SavedPlaces {
        var places = places
        var form = NetworkEditForm(.computer(computer.record == nil ? computer.with(places.record(of: computer)) : computer),
                                   found: found)
        body(&form)
        let saved = form.apply(to: &places)
        #expect(saved)
        return places
    }

    // MARK: Records (FR-001, FR-003, FR-004)

    @Test func savingUnchangedValuesLeavesNoTrace() {
        #expect(edited(found, found: nasPlace) { _ in }.computers.isEmpty)
        #expect(edited(found) { $0.name = "NAS" }.computers.isEmpty) // its own name
        let named = edited(found) { $0.name = "Office" }
        #expect(named.computers.count == 1)
        #expect(edited(found, in: named) { $0.name = "  " }.computers.isEmpty)
    }

    @Test func aShareRecordThatSaysNothingIsDropped() {
        var places = SavedPlaces()
        places.change(found) { $0.changeShare("media") { $0.readOnly = true } }
        #expect(places.found("nas")?.share("MEDIA")?.readOnly == true)
        places.change(found) { $0.changeShare("media") { $0.readOnly = false } }
        #expect(places.computers.isEmpty)
    }

    @Test func theListsAreBounded() {
        var places = SavedPlaces()
        for index in 0..<SavedPlaces.maxComputers { places.add(SavedComputer(host: "h\(index)")) }
        #expect(places.computers.count == SavedPlaces.maxComputers)
        let added = places.add(SavedComputer(host: "one-more"))
        let changed = places.change(found) { $0.pinned = true; return true }
        #expect(!added && !changed)
        #expect(places.computers.count == SavedPlaces.maxComputers)
        var record = SavedComputer(host: "h")
        for index in 0..<SavedPlaces.maxShares { record.changeShare("s\(index)") { $0.pinned = true } }
        #expect(record.shares.count == SavedPlaces.maxShares)
        let more = record.changeShare("one-more") { $0.pinned = true }
        let known = record.changeShare("s1") { $0.hidden = true } // a known one still changes
        #expect(!more && known)
    }

    @Test func aTypedAddressIsSavedOnlyWhenItsShareIsChanged() {
        let typed = NetworkComputer(typed: NetworkEndpoint(host: "far.example", port: nil, kind: .smb))
        var places = SavedPlaces()
        #expect(places.record(of: typed) == nil)
        places.change(typed) { $0.changeShare("data") { $0.readOnly = true } }
        #expect(places.computers.count == 1 && places.computers[0].isAdded && places.computers[0].host == "far.example")
        #expect(places.record(of: typed)?.share("data")?.readOnly == true)
        // The default port is the same address.
        #expect(places.added(at: NetworkEndpoint(host: "FAR.example.", port: 445, kind: .smb)) != nil)
        #expect(places.added(at: NetworkEndpoint(host: "far.example", port: 446, kind: .smb)) == nil)
    }

    // MARK: The file (FR-002, FR-005)

    var sample: SavedPlaces {
        SavedPlaces(computers: [
            SavedComputer(foundName: "NAS", foundKind: .afp, name: "Büro “1”", host: "nas.local", port: 1445, kind: .smb,
                          connectAs: .user("anna"), pinned: true, hidden: true,
                          shares: [SavedShare(share: "media", name: "Films", connectAs: .guest, readOnly: true, pinned: true),
                                   SavedShare(share: "work", connectAs: .user("bob"), hidden: true)]),
            SavedComputer(host: "backup.example.lan"),
        ])
    }

    @Test func everythingSavedComesBack() {
        let sample = sample // its ids are new each time
        #expect(SavedPlacesCodec.decode(SavedPlacesCodec.encode(sample)) == sample)
        #expect(SavedPlacesCodec.decode(SavedPlacesCodec.encode(SavedPlaces())) == SavedPlaces())
    }

    @Test func onlyTheAllowedKeysAreWritten() throws {
        let data = SavedPlacesCodec.encode(sample)
        var keys = Set<String>()
        func collect(_ value: Any) {
            if let object = value as? [String: Any] {
                keys.formUnion(object.keys)
                object.values.forEach(collect)
            }
            (value as? [Any])?.forEach(collect)
        }
        collect(try JSONSerialization.jsonObject(with: data))
        // Constitution 5.0.0, Principle III: nothing else, and never a password.
        #expect(keys.isSubset(of: ["version", "computers", "id", "foundName", "foundProtocol", "foundHost", "foundPort",
                                   "name", "host", "port", "protocol", "user", "pinned", "hidden", "shares", "share",
                                   "guest", "readOnly"]), "\(keys)")
    }

    @Test func badEntriesAreDroppedOneByOne() throws {
        let id = UUID().uuidString
        let json = """
        {"version": 1, "computers": [
          {"id": "\(id)", "host": "good.lan", "port": 99999, "user": "anna", "password": "x", "shares": [{"share": ""}, 7]},
          {"id": "\(id)", "host": "same-id.lan"},
          {"id": "nonsense", "host": "a.lan"},
          {"id": "\(UUID().uuidString)"},
          {"id": "\(UUID().uuidString)", "host": "smb://x/y"},
          {"id": "\(UUID().uuidString)", "foundName": "NAS", "pinned": true},
          {"id": "\(UUID().uuidString)", "foundName": "nas", "hidden": true},
          {"id": "\(UUID().uuidString)", "foundName": "Nothing to say"}, 12]}
        """
        let places = try #require(SavedPlacesCodec.decode(Data(json.utf8)))
        #expect(places.computers.map(\.key) == ["saved:" + id, "nas"])
        #expect(places.computers[0].port == nil && places.computers[0].connectAs == .user("anna"))
        #expect(!String(decoding: SavedPlacesCodec.encode(places), as: UTF8.self).contains("password"))
        #expect(SavedPlacesCodec.decode(Data(#"{"version": 2, "computers": []}"#.utf8)) == nil)
        #expect(SavedPlacesCodec.decode(Data("not json".utf8)) == nil)
        #expect(SavedPlacesCodec.decode(Data(count: SavedPlacesCodec.maxBytes + 1)) == nil)
    }

    @MainActor @Test func theBookReadsOnFirstUseAndWritesPrivately() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fm-places-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: SavedPlacesBook.fileName)
        let book = SavedPlacesBook(folder: folder)
        #expect(!book.isLoaded)
        #expect(book.places.computers.isEmpty && book.isLoaded)
        #expect(!FileManager.default.fileExists(atPath: file.path)) // reading writes nothing
        var told = 0
        let token = book.addObserver { told += 1 }
        #expect(book.change { $0.add(SavedComputer(host: "a.lan")) })
        #expect(book.change { _ in true }) // no change: no write, nobody told
        #expect(told == 1 && !book.lastSaveFailed)
        book.removeObserver(token)
        let mode = { (path: String) in try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        let modes = [try mode(file.path), try mode(folder.path)]
        #expect(modes == [0o600, 0o700])
        #expect(SavedPlacesBook(folder: folder).places == book.places)

        // A file that can't be read is set aside, not overwritten.
        try Data("broken".utf8).write(to: file)
        let again = SavedPlacesBook(folder: folder)
        #expect(again.places.computers.isEmpty)
        let aside = try String(contentsOf: folder.appending(path: "network.json.bad"), encoding: .utf8)
        #expect(aside == "broken")
    }

    // MARK: The list (FR-010 – FR-013)

    func browser(_ services: Set<NetworkService>, _ places: SavedPlaces) -> NetworkBrowser {
        var browser = NetworkBrowser(places: places)
        browser.update(services: services)
        return browser
    }

    @Test func addedAndFoundComputersAreListedByShownName() {
        var places = edited(found) { $0.name = "Zeta" }
        places.add(SavedComputer(name: "Backup", host: "backup.lan"))
        let list = browser([nas, studio], places)
        #expect(list.rows.map(\.name) == ["Backup", "Studio", "Zeta", NetworkText.connectToServer])
        #expect(list.rows.map(\.state) == [NetworkText.saved, "", NetworkText.edited, ""])
        #expect(list.rows.map(\.searchName) == ["Backup", "Studio", "Zeta", nil])
    }

    @Test func aFoundComputersRecordShowsOnlyWhileFoundUnlessItHasAHost() {
        let renamed = edited(found) { $0.name = "Office" }
        #expect(browser([], renamed).isEmpty)
        let placed = edited(found) { $0.host = "10.0.0.9" }
        #expect(browser([], placed).rows.map(\.name) == ["NAS", NetworkText.connectToServer])
        #expect(browser([nas], placed).computers.count == 1) // not twice
    }

    @Test func theUsersAddressComesFirst() {
        var list = browser([nas], SavedPlaces())
        list.remember(nasPlace, for: list.computers[0])
        #expect(list.endpoint(for: list.computers[0]) == nasPlace)
        list.update(places: edited(found) { $0.port = "2000" })
        #expect(list.endpoint(for: list.computers[0])?.serverURL.absoluteString == "smb://nas.local:2000")
        list.update(places: edited(found) { $0.host = "Other.LAN."; $0.kind = .afp })
        #expect(list.endpoint(for: list.computers[0])?.serverURL.absoluteString == "afp://other.lan")
        #expect(list.rows[0].kind == "AFP")
        // Back to what was found.
        list.update(places: SavedPlaces())
        #expect(list.endpoint(for: list.computers[0]) == nasPlace)
    }

    @Test func hiddenRowsAreCountedAndShownOnRequest() {
        var places = SavedPlaces()
        places.change(found) { $0.hidden = true; return true }
        var list = browser([nas, studio], places)
        #expect(list.rows.map(\.name) == ["Studio", NetworkText.connectToServer])
        #expect(list.statusLine.hasSuffix(NetworkText.hiddenCount(1)))
        #expect(list.action(for: .toggleShowHidden) == .showHidden(true))
        list.setShowsHidden(true)
        #expect(list.rows.map(\.name) == ["NAS", "Studio", NetworkText.connectToServer])
        #expect(list.rows[0].isHidden && list.rows[0].state == NetworkText.hidden)
        // Every computer hidden: the list is empty, not broken.
        places.change(NetworkComputer(name: "Studio", kinds: [.smb])) { $0.hidden = true; return true }
        #expect(browser([nas, studio], places).isEmpty)
    }

    @Test func theCursorStaysOnARenamedComputer() {
        var list = browser([nas, studio], SavedPlaces())
        #expect(list.cursorRow?.name == "NAS")
        list.update(places: edited(found) { $0.name = "Zeta" })
        #expect(list.cursorRow?.name == "Zeta" && list.cursor == 1)
    }

    @Test func shareSettingsShowInTheShares() {
        var places = SavedPlaces()
        places.change(found) { record in
            record.connectAs = .user("anna")
            record.changeShare("media") { $0.name = "Films"; $0.connectAs = .guest }
            return record.changeShare("old") { $0.hidden = true }
        }
        var list = browser([nas], places)
        list.showShares(["media", "old", "work"], of: list.computers[0], at: nasPlace)
        #expect(list.rows.map(\.name) == ["..", "Films", "work"])
        guard case .share(let films) = list.rows[1], case .share(let work) = list.rows[2] else { Issue.record(); return }
        #expect(films.name == "media") // what is mounted
        #expect(films.connectAs(on: list.computers[0]) == .guest)
        #expect(work.connectAs(on: list.computers[0]) == .user("anna")) // as its computer
        // A change while the shares show reaches them.
        list.update(places: SavedPlaces())
        #expect(list.rows.map(\.name) == ["..", "media", "old", "work"])
    }

    // MARK: Keys (FR-040, FR-043, FR-045)

    @Test func functionKeysMapToTheListsKeys() {
        func key(_ code: UInt16, _ modifiers: KeyModifiers = []) -> NetworkKey? {
            .from(KeyPress(keyCode: code, characters: "", modifiers: modifiers))
        }
        #expect([99, 118, 96, 97, 98, 100].map { key($0) } == [.properties, .edit, .duplicate, .rename, .add, .remove])
        #expect(key(97, .shift) == .rename)
        #expect(key(118, .shift) == nil && key(96, .command) == nil && key(36) == nil)
    }

    @Test func f8DependsOnTheRow() {
        var places = SavedPlaces()
        places.add(SavedComputer(name: "Added", host: "a.lan"))
        places = edited(found, in: places) { $0.name = "Edited" }
        var list = browser([nas, studio], places)
        #expect(list.rows.map(\.name).dropLast() == ["Added", "Edited", "Studio"])
        guard case .remove? = list.action(for: .remove) else { Issue.record("added"); return }
        list.moveCursor(to: 1)
        guard case .forget? = list.action(for: .forget) else { Issue.record("edited"); return }
        list.moveCursor(to: 2)
        #expect(list.action(for: .remove) == .remove(list.rows[2]))
        list.moveCursor(to: 3) // Connect to Server…: only Add (and open)
        #expect(list.availableKeys == [.open, .up, .close, .connectToServer, .add])
    }

    @Test func ejectOnAComputerTakesAllItsShares() throws {
        var list = browser([nas, studio], SavedPlaces())
        list.remember(nasPlace, for: list.computers[0])
        #expect(list.action(for: .eject) == nil)
        let mounted = try ["public", "media"].map {
            try #require(MountedShare(from: "//nas.local:1445/\($0)", on: URL(filePath: "/x/\($0)")))
        }
        let other = try #require(MountedShare(from: "//studio.local/work", on: URL(filePath: "/x/work")))
        list.update(mounted: mounted + [other])
        #expect(list.action(for: .eject) == .ejectAll(list.computers[0], [mounted[1], mounted[0]]))
    }

    @Test func theKeyBarFollowsTheRow() {
        let list = browser([nas], SavedPlaces())
        let cells = FunctionKeyBar.networkCells(shift: false, available: list.availableKeys, canAct: true)
        #expect(cells.map(\.action) == [.networkInfo, .networkEdit, .networkDuplicate, .networkRename, .networkAdd,
                                        .networkRemove, nil])
        #expect(cells.filter(\.enabled).count == 6)
        #expect(FunctionKeyBar.networkCells(shift: false, available: list.availableKeys, canAct: false).allSatisfy { !$0.enabled })
        #expect(FunctionKeyBar.networkCells(shift: true, available: list.availableKeys, canAct: true).compactMap(\.action)
            == [.networkRename])
    }

    // MARK: The form (FR-031, FR-032)

    @Test func theFormSaysWhatIsWrong() {
        var form = NetworkEditForm(.newComputer)
        #expect(form.problem == .host) // an added computer needs its address
        for bad in ["smb://nas.local", "nas local", "nas/media", "anna@nas", "nas:445", "."] {
            form.host = bad
            #expect(form.problem == .host, "\(bad)")
        }
        for good in ["nas.local", "192.0.2.7", " nas ", "büro.local"] {
            form.host = good
            #expect(form.problem == nil, "\(good)")
        }
        for bad in ["0", "65536", "x", "-1"] {
            form.port = bad
            #expect(form.problem == .port, "\(bad)")
        }
        form.port = "445"
        form.connect = .user
        #expect(form.problem == .user)
        form.user = "anna:secret" // would be a password
        #expect(form.problem == .user)
        var places = SavedPlaces()
        let refused = !form.apply(to: &places)
        #expect(refused && places.computers.isEmpty)
        form.user = "anna"
        let saved = form.apply(to: &places)
        #expect(saved)
        #expect(places.computers.first?.connectAs == .user("anna"))
    }

    @Test func aFoundComputerNeedsNoAddressAndOffersItsProtocols() {
        var form = NetworkEditForm(.computer(found), found: nasPlace)
        #expect(form.isFound && form.problem == nil && !form.hasOwnAddress)
        #expect(form.name == "NAS" && form.host == "nas.local" && form.port == "1445") // real values, not hints
        form.kind = .afp
        #expect(form.kinds == [.smb] && form.problem == .kind)
        form.host = "other.lan"
        #expect(form.problem == nil && form.hasOwnAddress)
        form.useFoundValues()
        #expect(form.host == "nas.local" && form.port == "1445" && form.kind == .smb && !form.hasOwnAddress)
    }

    @Test func onlyWhatDiffersFromTheFoundValuesIsSaved() {
        #expect(edited(found, found: nasPlace) { $0.host = " NAS.local " }.computers.isEmpty)
        #expect(edited(found, found: nasPlace) { ($0.host, $0.port) = ("", "") }.computers.isEmpty)
        let port = edited(found, found: nasPlace) { $0.port = "2445" }.computers.first
        #expect(port?.port == 2445 && port?.host == nil)
        let moved = edited(found, found: nasPlace) { $0.host = "other.lan" }.computers.first
        #expect(moved?.host == "other.lan" && moved?.port == 1445) // the port the form showed
    }

    @Test func aLookUpFillsTheEmptyFieldsOnly() {
        var form = NetworkEditForm(.computer(found))
        #expect(form.name == "NAS" && form.host.isEmpty && form.problem == nil)
        var typed = form
        form.lookedUp(nasPlace)
        #expect(form.host == "nas.local" && form.port == "1445" && !form.hasOwnAddress)
        typed.host = "other.lan"
        typed.lookedUp(nasPlace)
        #expect(typed.host == "other.lan" && typed.port.isEmpty && typed.hasOwnAddress)
    }

    @Test func theFoundPortGoesWithItsProtocol() {
        var form = NetworkEditForm(.computer(NetworkComputer(name: "NAS", kinds: [.smb, .afp])), found: nasPlace)
        form.choose(.afp)
        #expect(form.port.isEmpty && form.problem == nil)
        form.choose(.smb)
        #expect(form.port == "1445" && !form.hasOwnAddress)
    }

    @Test func anAddedComputersOwnNameFollowsItsHost() {
        let record = SavedComputer(host: "a.lan")
        var form = NetworkEditForm(.computer(NetworkComputer(record: record)))
        #expect(form.name == "a.lan")
        form.host = "b.lan"
        var places = SavedPlaces(computers: [record])
        let saved = form.apply(to: &places)
        #expect(saved && places.computers.first?.name == nil && places.computers.first?.host == "b.lan")
    }

    @Test func theFormStartsWithWhatIsSaved() {
        let record = sample.computers[0]
        let form = NetworkEditForm(.computer(NetworkComputer(record: record)))
        #expect(form.name == "Büro “1”" && form.host == "nas.local" && form.port == "1445" && form.kind == .smb)
        #expect(form.connect == .user && form.user == "anna" && form.pinned)
        let share = NetworkEditForm(.share(NetworkShare(name: "media", record: record.shares[0]), computer: NetworkComputer(record: record)))
        #expect(share.name == "Films" && share.connect == .guest && share.readOnly && share.pinned)
        let plain = NetworkEditForm(.share(NetworkShare(name: "x"), computer: found))
        #expect(plain.connect == .sameAsComputer && plain.choices == [.sameAsComputer, .guest, .user])
        // Saving it unchanged changes nothing.
        var places = SavedPlaces(computers: [record])
        let saved = form.apply(to: &places)
        #expect(saved && places.computers[0].shares == record.shares && places.computers[0].hidden)
    }

    // MARK: Location menu (FR-050)

    func networkRows(_ places: SavedPlaces, mounted: [MountedShare] = []) -> [LocationItem] {
        LocationMenu.build(current: nil, home: URL(filePath: "/Users/me"), volumes: [], cloud: [], favorites: [],
                           network: true, pins: places.pins, mountedShares: mounted, isFolder: { _ in false })
            .first { $0.section == .network }?.items ?? []
    }

    @Test func pinsAreListedComputersFirst() throws {
        var places = SavedPlaces()
        places.change(found, endpoint: nasPlace) { record in
            record.pinned = true
            return record.changeShare("media") { $0.pinned = true; $0.name = "Films" }
        }
        places.add(SavedComputer(name: "Backup", host: "backup.lan", pinned: true))
        places.add(SavedComputer(name: "Not pinned", host: "x.lan"))
        let rows = networkRows(places)
        #expect(rows.map(\.title) == ["Backup", "NAS", NetworkText.pinnedShare("Films", computer: "NAS"), NetworkText.network])
        #expect(rows[2].tooltip == "smb://nas.local:1445/media")
        // Mounted: the mounted share's own row stands for it. Another server's share of that name doesn't.
        let mounted = try #require(MountedShare(from: "//nas.local:1445/media", on: URL(filePath: "/Volumes/media")))
        #expect(networkRows(places, mounted: [mounted]).count == 3)
        let other = try #require(MountedShare(from: "//other.local/media", on: URL(filePath: "/Volumes/media")))
        #expect(networkRows(places, mounted: [other]).count == 4)
    }

    // MARK: Properties

    @Test func propertiesShowTheUsersSettings() throws {
        let record = sample.computers[0]
        let computer = NetworkComputer(record: record)
        let shown = try #require(NetworkProperties.make(.computer(computer, mounted: 0), computer: computer,
                                                        endpoint: computer.fixedEndpoint, resolving: false))
        #expect(shown.title == "Büro “1”" && shown.subtitle == "NAS · SMB · Edited")
        #expect(shown.rows.contains(PanelRow(NetworkText.connectAs, "anna")))
        let share = NetworkShare(name: "work", record: record.shares[1])
        let facts = try #require(NetworkProperties.make(.share(share), computer: computer, endpoint: computer.fixedEndpoint,
                                                        resolving: false))
        #expect(facts.rows.contains(PanelRow(NetworkText.connectAs, "bob")))
    }
}
