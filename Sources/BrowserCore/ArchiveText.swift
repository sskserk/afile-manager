import Foundation

/// 050: the archive feature's words (FR-124: every string in all 13 tables). The UI word is "Archive", never "Pack".
public enum ArchiveText {
    // MARK: Capability reasons (FR-063, FR-125)

    public static var protectedRAR: String { L10n.tr("arc.reason.protectedRAR") }
    public static var rarReadOnly: String { L10n.tr("arc.reason.rar") }
    public static var compressedTar: String { L10n.tr("arc.reason.compressedTar") }
    public static var splitReadOnly: String { L10n.tr("arc.reason.split") }
    public static var singleFileReadOnly: String { L10n.tr("arc.reason.singleFile") }
    public static var readOnlyVolume: String { L10n.tr("arc.reason.readOnlyVolume") }
    public static var insideArchive: String { L10n.tr("arc.reason.inside") }
    public static var onServer: String { L10n.tr("arc.reason.server") }
    public static var tarNoPassword: String { L10n.tr("arc.reason.tarNoPassword") }
    public static var zipCantHide: String { L10n.tr("arc.reason.zipCantHide") }
    public static var onlySevenZipHides: String { L10n.tr("arc.reason.onlySevenZipHides") }
    public static var onlySevenZipSplits: String { L10n.tr("arc.reason.onlySevenZipSplits") }
    public static var alreadyProtected: String { L10n.tr("arc.reason.alreadyProtected") }
    public static var notProtected: String { L10n.tr("arc.reason.notProtected") }
    public static var notInArchive: String { L10n.tr("arc.reason.notInArchive") }
    public static var noArchives: String { L10n.tr("arc.reason.noArchives") }

    public static func cantCreate(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.cantCreate", format.displayName) }
    public static func readOnlyFormat(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.readOnlyFormat", format.displayName) }
    public static func noPasswordFormat(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.noPassword", format.displayName) }

    /// FR-003.
    public static func badge(_ format: String, writable: Bool) -> String {
        L10n.tr(writable ? "arc.badge.readWrite" : "arc.badge.readOnly", format)
    }

    // MARK: Pane (FR-001–FR-006)

    public static var compressedColumn: String { L10n.tr("arc.column.compressed") }
    public static var lockLabel: String { L10n.tr("arc.ax.lock") }
    public static var archiveTab: String { L10n.tr("arc.ax.tab") }
    public static var nameEncodingMenu: String { L10n.tr("arc.menu.nameEncoding") }
    public static var nameEncodingAuto: String { L10n.tr("arc.encoding.auto") }

    /// FR-002: "whole archive 3,412 items, 1.2 GB compressed to 840 MB".
    public static func whole(items: Int, size: Int64, packed: Int64?) -> String {
        if let packed, packed > 0 {
            return L10n.tr("arc.status.wholePacked", L10n.number(items), SizeText.string(bytes: size),
                           SizeText.string(bytes: packed))
        }
        return L10n.tr("arc.status.whole", L10n.number(items), SizeText.string(bytes: size))
    }

    // MARK: Function keys (FR-121)

    public static var keyExtract: String { L10n.tr("arc.key.extract") }
    public static var keyMoveOut: String { L10n.tr("arc.key.moveOut") }
    public static var keyAdd: String { L10n.tr("arc.key.add") }
    public static var keyMoveIn: String { L10n.tr("arc.key.moveIn") }
    public static var keyArchive: String { L10n.tr("arc.key.archive") }

    // MARK: Menus (FR-042, FR-122)

    public static var menuSubmenu: String { L10n.tr("arc.menu.submenu") }
    public static var menuArchive: String { L10n.tr("arc.menu.archive") }
    public static var menuQuick: String { L10n.tr("arc.menu.quick") }
    public static var menuExtract: String { L10n.tr("arc.menu.extract") }
    public static var menuTest: String { L10n.tr("arc.menu.test") }
    public static var menuAddPassword: String { L10n.tr("arc.menu.addPassword") }
    public static var menuChangePassword: String { L10n.tr("arc.menu.changePassword") }
    public static var menuRemovePassword: String { L10n.tr("arc.menu.removePassword") }
    public static var menuEachOwn: String { L10n.tr("arc.menu.eachOwn") }
    public static var menuOpenInPane: String { L10n.tr("arc.menu.openInPane") }
    public static func menuArchiveTo(_ name: String) -> String { L10n.tr("arc.menu.archiveTo", name) }

    // MARK: Archive sheet (FR-040, FR-080)

    public static var sheetTitle: String { L10n.tr("arc.sheet.title") }
    public static var archiveLabel: String { L10n.tr("arc.sheet.archive") }
    public static var formatLabel: String { L10n.tr("arc.sheet.format") }
    public static var compressionLabel: String { L10n.tr("arc.sheet.compression") }
    public static var keepPaths: String { L10n.tr("arc.sheet.keepPaths") }
    public static var eachOwn: String { L10n.tr("arc.sheet.eachOwn") }
    public static var moveInto: String { L10n.tr("arc.sheet.moveInto") }
    public static var leaveOutExtras: String { L10n.tr("arc.sheet.leaveOut") }
    public static var splitParts: String { L10n.tr("arc.sheet.split") }
    public static var splitUnit: String { L10n.tr("arc.sheet.splitUnit") }
    public static var protect: String { L10n.tr("arc.sheet.protect") }
    public static var passwordLabel: String { L10n.tr("arc.sheet.password") }
    public static var againLabel: String { L10n.tr("arc.sheet.again") }
    public static var show: String { L10n.tr("arc.sheet.show") }
    public static var suggest: String { L10n.tr("arc.sheet.suggest") }
    public static var encryptionLabel: String { L10n.tr("arc.sheet.encryption") }
    public static var encryptionAES: String { L10n.tr("arc.sheet.aes") }
    public static var encryptionZipCrypto: String { L10n.tr("arc.sheet.zipCrypto") }
    public static var hideNames: String { L10n.tr("arc.sheet.hideNames") }
    public static var keepSafe: String { L10n.tr("arc.sheet.keepSafe") }
    public static var archiveButton: String { L10n.tr("arc.sheet.button") }
    public static var storeHint: String { L10n.tr("arc.sheet.storeHint") }
    public static var passwordsMatch: String { L10n.tr("arc.pw.match") }
    public static var passwordsDiffer: String { L10n.tr("arc.pw.differ") }
    public static var strengthWeak: String { L10n.tr("arc.pw.weak") }
    public static var strengthFair: String { L10n.tr("arc.pw.fair") }
    public static var strengthStrong: String { L10n.tr("arc.pw.strong") }
    public static var nameExists: String { L10n.tr("arc.sheet.nameExists") }
    public static func nameCantTake(_ reason: String) -> String { L10n.tr("arc.sheet.cantTake", reason) }
    public static func addsTo(_ name: String) -> String { L10n.tr("arc.sheet.addsTo", name) }
    public static func archiveAgain(_ format: String) -> String { L10n.tr("arc.sheet.archiveAgain", format) }

    // MARK: Extract sheet (FR-021, FR-022)

    public static var extractTitle: String { L10n.tr("arc.extract.title") }
    public static var toLabel: String { L10n.tr("arc.extract.to") }
    public static var intoLabel: String { L10n.tr("arc.extract.into") }
    public static var intoFolderNamed: String { L10n.tr("arc.extract.intoNamed") }
    public static var intoStraight: String { L10n.tr("arc.extract.straight") }
    public static var existingLabel: String { L10n.tr("arc.extract.existing") }
    public static var existingAsk: String { L10n.tr("arc.extract.ask") }
    public static var existingSkip: String { L10n.tr("arc.extract.skip") }
    public static var existingKeepBoth: String { L10n.tr("arc.extract.keepBoth") }
    public static var existingReplaceOlder: String { L10n.tr("arc.extract.replaceOlder") }
    public static var deleteAfter: String { L10n.tr("arc.extract.deleteAfter") }
    public static var testOnly: String { L10n.tr("arc.extract.testOnly") }
    public static var extractButton: String { L10n.tr("arc.extract.button") }
    public static func expected(size: Int64, items: Int) -> String {
        L10n.tr("arc.extract.expected", SizeText.string(bytes: size), L10n.number(items))
    }
    public static func notEnoughSpace(missing: Int64) -> String {
        L10n.tr("arc.extract.noSpace", SizeText.string(bytes: missing))
    }

    // MARK: Password sheets (FR-082, FR-085)

    public static func protectedTitle(_ name: String) -> String { L10n.tr("arc.pw.title", name) }
    public static var openButton: String { L10n.tr("arc.pw.open") }
    public static var wrongPassword: String { L10n.tr("arc.pw.wrong") }
    public static var capsLock: String { L10n.tr("arc.pw.capsLock") }
    public static var oldPassword: String { L10n.tr("arc.pw.old") }
    public static var newPassword: String { L10n.tr("arc.pw.new") }
    public static var changeButton: String { L10n.tr("arc.pw.change") }
    public static var addButton: String { L10n.tr("arc.pw.add") }
    public static func removeTitle(_ name: String) -> String { L10n.tr("arc.pw.removeTitle", name) }
    public static var removeWarning: String { L10n.tr("arc.pw.removeWarning") }
    public static var removeButton: String { L10n.tr("arc.pw.remove") }

    // MARK: Add sheet (FR-060)

    public static func addTitle(_ name: String) -> String { L10n.tr("arc.add.title", name) }
    public static var compressionAsArchive: String { L10n.tr("arc.add.asArchive") }

    // MARK: Progress and results (FR-023, FR-024, FR-043, FR-044)

    public static func extracting(_ name: String, done: Int, total: Int) -> String {
        L10n.tr("arc.act.extracting", name, L10n.number(done), L10n.number(total))
    }
    public static func archiving(_ name: String, done: Int, total: Int) -> String {
        L10n.tr("arc.act.archiving", name, L10n.number(done), L10n.number(total))
    }
    public static func testing(_ name: String) -> String { L10n.tr("arc.act.testing", name) }
    public static func changing(_ name: String) -> String { L10n.tr("arc.act.changing", name) }
    public static func reading(_ name: String) -> String { L10n.tr("arc.act.reading", name) }

    public static func extracted(files: Int, into folder: String) -> String {
        L10n.tr("arc.result.extracted", L10n.number(files), folder)
    }
    public static func stoppedExtract(done: Int, total: Int) -> String {
        L10n.tr("arc.result.stoppedExtract", L10n.number(done), L10n.number(total))
    }
    public static func archived(items: Int, into name: String, from: Int64, to: Int64) -> String {
        L10n.tr("arc.result.archived", L10n.number(items), name, SizeText.string(bytes: from), SizeText.string(bytes: to))
    }
    public static var stoppedArchive: String { L10n.tr("arc.result.stoppedArchive") }
    public static func testOK(items: Int) -> String { L10n.tr("arc.result.testOK", L10n.number(items)) }
    public static func testDamaged(damaged: Int, good: Int) -> String {
        L10n.tr("arc.result.testDamaged", L10n.number(damaged), L10n.number(good))
    }
    public static func changed(_ name: String) -> String { L10n.tr("arc.result.changed", name) }
    public static var stoppedChange: String { L10n.tr("arc.result.stoppedChange") }
    public static func skippedUnsafe(_ count: Int) -> String { L10n.tr("arc.result.unsafe", L10n.number(count)) }

    // MARK: Errors (FR-115)

    /// "IMG_0412.HEIC in photos.zip: damaged data".
    public static func entryError(entry: String, archive: String, reason: String) -> String {
        L10n.tr("arc.error.entry", entry, archive, reason)
    }
    public static func archiveError(archive: String, reason: String) -> String {
        L10n.tr("arc.error.archive", archive, reason)
    }
    public static var damaged: String { L10n.tr("arc.error.damaged") }
    public static var unsupported: String { L10n.tr("arc.error.unsupported") }
    public static var notAnArchive: String { L10n.tr("arc.error.notArchive") }
    public static var readFailed: String { L10n.tr("arc.error.read") }
    public static var writeFailed: String { L10n.tr("arc.error.write") }
    public static var readBackFailed: String { L10n.tr("arc.error.readBack") }
    public static var unsafePath: String { L10n.tr("arc.error.unsafePath") }
    public static var linkOutside: String { L10n.tr("arc.error.linkOutside") }
    public static var deviceSkipped: String { L10n.tr("arc.error.device") }
    public static func bombQuestion(name: String, size: Int64) -> String {
        L10n.tr("arc.bomb.question", name, SizeText.string(bytes: size))
    }
    public static var bombGoOn: String { L10n.tr("arc.bomb.goOn") }
    public static var busyArchive: String { L10n.tr("arc.busy") }

    // MARK: Drag and drop (FR-026, FR-060)

    /// A drag out of a protected archive whose password isn't in memory: the drag doesn't start.
    public static func dragNeedsPassword(_ archive: String) -> String { L10n.tr("arc.drag.needsPassword", archive) }

    // MARK: Settings › Archives (FR-100, FR-101)

    public static var settingsTab: String { L10n.tr("arc.settings.tab") }
    public static var settingsNew: String { L10n.tr("arc.settings.new") }
    public static var settingsNameAfter: String { L10n.tr("arc.settings.nameAfter") }
    public static var nameAfterItem: String { L10n.tr("arc.settings.nameItem") }
    public static var nameAfterFolder: String { L10n.tr("arc.settings.nameFolder") }
    public static var nameAfterFolderDate: String { L10n.tr("arc.settings.nameFolderDate") }
    public static var settingsLeaveOut: String { L10n.tr("arc.settings.leaveOut") }
    public static var settingsReadBack: String { L10n.tr("arc.settings.readBack") }
    public static var settingsQuick: String { L10n.tr("arc.settings.quick") }
    public static var settingsSolid: String { L10n.tr("arc.settings.solid") }
    public static var settingsOpening: String { L10n.tr("arc.settings.opening") }
    public static var settingsReturnOpens: String { L10n.tr("arc.settings.returnOpens") }
    public static var settingsShowCompressed: String { L10n.tr("arc.settings.showCompressed") }
    public static var settingsLibraries: String { L10n.tr("arc.settings.libraries") }
}
