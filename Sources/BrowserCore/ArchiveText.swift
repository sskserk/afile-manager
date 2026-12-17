import Foundation

/// 050: the archive feature's words (FR-124: every string in all 13 tables). The UI word is "Archive", never "Pack".
public enum ArchiveText {
    // MARK: Capability reasons (FR-063, FR-125)

    public static let protectedRAR = L10n.tr("arc.reason.protectedRAR")
    public static let rarReadOnly = L10n.tr("arc.reason.rar")
    public static let compressedTar = L10n.tr("arc.reason.compressedTar")
    public static let splitReadOnly = L10n.tr("arc.reason.split")
    public static let singleFileReadOnly = L10n.tr("arc.reason.singleFile")
    public static let readOnlyVolume = L10n.tr("arc.reason.readOnlyVolume")
    public static let insideArchive = L10n.tr("arc.reason.inside")
    public static let onServer = L10n.tr("arc.reason.server")
    public static let tarNoPassword = L10n.tr("arc.reason.tarNoPassword")
    public static let zipCantHide = L10n.tr("arc.reason.zipCantHide")
    public static let onlySevenZipHides = L10n.tr("arc.reason.onlySevenZipHides")
    public static let onlySevenZipSplits = L10n.tr("arc.reason.onlySevenZipSplits")
    public static let alreadyProtected = L10n.tr("arc.reason.alreadyProtected")
    public static let notProtected = L10n.tr("arc.reason.notProtected")
    public static let notInArchive = L10n.tr("arc.reason.notInArchive")
    public static let noArchives = L10n.tr("arc.reason.noArchives")

    public static func cantCreate(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.cantCreate", format.displayName) }
    public static func readOnlyFormat(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.readOnlyFormat", format.displayName) }
    public static func noPasswordFormat(_ format: ArchiveFormat) -> String { L10n.tr("arc.reason.noPassword", format.displayName) }

    /// FR-003.
    public static func badge(_ format: String, writable: Bool) -> String {
        L10n.tr(writable ? "arc.badge.readWrite" : "arc.badge.readOnly", format)
    }

    // MARK: Pane (FR-001–FR-006)

    public static let compressedColumn = L10n.tr("arc.column.compressed")
    public static let lockLabel = L10n.tr("arc.ax.lock")
    public static let archiveTab = L10n.tr("arc.ax.tab")
    public static let nameEncodingMenu = L10n.tr("arc.menu.nameEncoding")
    public static let nameEncodingAuto = L10n.tr("arc.encoding.auto")

    /// FR-002: "whole archive 3,412 items, 1.2 GB compressed to 840 MB".
    public static func whole(items: Int, size: Int64, packed: Int64?) -> String {
        if let packed, packed > 0 {
            return L10n.tr("arc.status.wholePacked", L10n.number(items), SizeText.string(bytes: size),
                           SizeText.string(bytes: packed))
        }
        return L10n.tr("arc.status.whole", L10n.number(items), SizeText.string(bytes: size))
    }

    // MARK: Function keys (FR-121)

    public static let keyExtract = L10n.tr("arc.key.extract")
    public static let keyMoveOut = L10n.tr("arc.key.moveOut")
    public static let keyAdd = L10n.tr("arc.key.add")
    public static let keyMoveIn = L10n.tr("arc.key.moveIn")
    public static let keyArchive = L10n.tr("arc.key.archive")

    // MARK: Menus (FR-042, FR-122)

    public static let menuSubmenu = L10n.tr("arc.menu.submenu")
    public static let menuArchive = L10n.tr("arc.menu.archive")
    public static let menuQuick = L10n.tr("arc.menu.quick")
    public static let menuExtract = L10n.tr("arc.menu.extract")
    public static let menuTest = L10n.tr("arc.menu.test")
    public static let menuAddPassword = L10n.tr("arc.menu.addPassword")
    public static let menuChangePassword = L10n.tr("arc.menu.changePassword")
    public static let menuRemovePassword = L10n.tr("arc.menu.removePassword")
    public static let menuEachOwn = L10n.tr("arc.menu.eachOwn")
    public static let menuOpenInPane = L10n.tr("arc.menu.openInPane")
    public static func menuArchiveTo(_ name: String) -> String { L10n.tr("arc.menu.archiveTo", name) }

    // MARK: Archive sheet (FR-040, FR-080)

    public static let sheetTitle = L10n.tr("arc.sheet.title")
    public static let archiveLabel = L10n.tr("arc.sheet.archive")
    public static let formatLabel = L10n.tr("arc.sheet.format")
    public static let compressionLabel = L10n.tr("arc.sheet.compression")
    public static let keepPaths = L10n.tr("arc.sheet.keepPaths")
    public static let eachOwn = L10n.tr("arc.sheet.eachOwn")
    public static let moveInto = L10n.tr("arc.sheet.moveInto")
    public static let leaveOutExtras = L10n.tr("arc.sheet.leaveOut")
    public static let splitParts = L10n.tr("arc.sheet.split")
    public static let splitUnit = L10n.tr("arc.sheet.splitUnit")
    public static let protect = L10n.tr("arc.sheet.protect")
    public static let passwordLabel = L10n.tr("arc.sheet.password")
    public static let againLabel = L10n.tr("arc.sheet.again")
    public static let show = L10n.tr("arc.sheet.show")
    public static let suggest = L10n.tr("arc.sheet.suggest")
    public static let encryptionLabel = L10n.tr("arc.sheet.encryption")
    public static let encryptionAES = L10n.tr("arc.sheet.aes")
    public static let encryptionZipCrypto = L10n.tr("arc.sheet.zipCrypto")
    public static let hideNames = L10n.tr("arc.sheet.hideNames")
    public static let keepSafe = L10n.tr("arc.sheet.keepSafe")
    public static let archiveButton = L10n.tr("arc.sheet.button")
    public static let storeHint = L10n.tr("arc.sheet.storeHint")
    public static let passwordsMatch = L10n.tr("arc.pw.match")
    public static let passwordsDiffer = L10n.tr("arc.pw.differ")
    public static let strengthWeak = L10n.tr("arc.pw.weak")
    public static let strengthFair = L10n.tr("arc.pw.fair")
    public static let strengthStrong = L10n.tr("arc.pw.strong")
    public static let nameExists = L10n.tr("arc.sheet.nameExists")
    public static func nameCantTake(_ reason: String) -> String { L10n.tr("arc.sheet.cantTake", reason) }
    public static func addsTo(_ name: String) -> String { L10n.tr("arc.sheet.addsTo", name) }
    public static func archiveAgain(_ format: String) -> String { L10n.tr("arc.sheet.archiveAgain", format) }

    // MARK: Extract sheet (FR-021, FR-022)

    public static let extractTitle = L10n.tr("arc.extract.title")
    public static let toLabel = L10n.tr("arc.extract.to")
    public static let intoLabel = L10n.tr("arc.extract.into")
    public static let intoFolderNamed = L10n.tr("arc.extract.intoNamed")
    public static let intoStraight = L10n.tr("arc.extract.straight")
    public static let existingLabel = L10n.tr("arc.extract.existing")
    public static let existingAsk = L10n.tr("arc.extract.ask")
    public static let existingSkip = L10n.tr("arc.extract.skip")
    public static let existingKeepBoth = L10n.tr("arc.extract.keepBoth")
    public static let existingReplaceOlder = L10n.tr("arc.extract.replaceOlder")
    public static let deleteAfter = L10n.tr("arc.extract.deleteAfter")
    public static let testOnly = L10n.tr("arc.extract.testOnly")
    public static let extractButton = L10n.tr("arc.extract.button")
    public static func expected(size: Int64, items: Int) -> String {
        L10n.tr("arc.extract.expected", SizeText.string(bytes: size), L10n.number(items))
    }
    public static func notEnoughSpace(missing: Int64) -> String {
        L10n.tr("arc.extract.noSpace", SizeText.string(bytes: missing))
    }

    // MARK: Password sheets (FR-082, FR-085)

    public static func protectedTitle(_ name: String) -> String { L10n.tr("arc.pw.title", name) }
    public static let openButton = L10n.tr("arc.pw.open")
    public static let wrongPassword = L10n.tr("arc.pw.wrong")
    public static let capsLock = L10n.tr("arc.pw.capsLock")
    public static let oldPassword = L10n.tr("arc.pw.old")
    public static let newPassword = L10n.tr("arc.pw.new")
    public static let changeButton = L10n.tr("arc.pw.change")
    public static let addButton = L10n.tr("arc.pw.add")
    public static func removeTitle(_ name: String) -> String { L10n.tr("arc.pw.removeTitle", name) }
    public static let removeWarning = L10n.tr("arc.pw.removeWarning")
    public static let removeButton = L10n.tr("arc.pw.remove")

    // MARK: Add sheet (FR-060)

    public static func addTitle(_ name: String) -> String { L10n.tr("arc.add.title", name) }
    public static let compressionAsArchive = L10n.tr("arc.add.asArchive")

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
    public static let stoppedArchive = L10n.tr("arc.result.stoppedArchive")
    public static func testOK(items: Int) -> String { L10n.tr("arc.result.testOK", L10n.number(items)) }
    public static func testDamaged(damaged: Int, good: Int) -> String {
        L10n.tr("arc.result.testDamaged", L10n.number(damaged), L10n.number(good))
    }
    public static func changed(_ name: String) -> String { L10n.tr("arc.result.changed", name) }
    public static let stoppedChange = L10n.tr("arc.result.stoppedChange")
    public static func skippedUnsafe(_ count: Int) -> String { L10n.tr("arc.result.unsafe", L10n.number(count)) }

    // MARK: Errors (FR-115)

    /// "IMG_0412.HEIC in photos.zip: damaged data".
    public static func entryError(entry: String, archive: String, reason: String) -> String {
        L10n.tr("arc.error.entry", entry, archive, reason)
    }
    public static func archiveError(archive: String, reason: String) -> String {
        L10n.tr("arc.error.archive", archive, reason)
    }
    public static let damaged = L10n.tr("arc.error.damaged")
    public static let unsupported = L10n.tr("arc.error.unsupported")
    public static let notAnArchive = L10n.tr("arc.error.notArchive")
    public static let readFailed = L10n.tr("arc.error.read")
    public static let writeFailed = L10n.tr("arc.error.write")
    public static let readBackFailed = L10n.tr("arc.error.readBack")
    public static let unsafePath = L10n.tr("arc.error.unsafePath")
    public static let linkOutside = L10n.tr("arc.error.linkOutside")
    public static let deviceSkipped = L10n.tr("arc.error.device")
    public static func bombQuestion(name: String, size: Int64) -> String {
        L10n.tr("arc.bomb.question", name, SizeText.string(bytes: size))
    }
    public static let bombGoOn = L10n.tr("arc.bomb.goOn")
    public static let busyArchive = L10n.tr("arc.busy")

    // MARK: Drag and drop (FR-026, FR-060)

    /// A drag out of a protected archive whose password isn't in memory: the drag doesn't start.
    public static func dragNeedsPassword(_ archive: String) -> String { L10n.tr("arc.drag.needsPassword", archive) }

    // MARK: Settings › Archives (FR-100, FR-101)

    public static let settingsTab = L10n.tr("arc.settings.tab")
    public static let settingsNew = L10n.tr("arc.settings.new")
    public static let settingsNameAfter = L10n.tr("arc.settings.nameAfter")
    public static let nameAfterItem = L10n.tr("arc.settings.nameItem")
    public static let nameAfterFolder = L10n.tr("arc.settings.nameFolder")
    public static let nameAfterFolderDate = L10n.tr("arc.settings.nameFolderDate")
    public static let settingsLeaveOut = L10n.tr("arc.settings.leaveOut")
    public static let settingsReadBack = L10n.tr("arc.settings.readBack")
    public static let settingsQuick = L10n.tr("arc.settings.quick")
    public static let settingsSolid = L10n.tr("arc.settings.solid")
    public static let settingsOpening = L10n.tr("arc.settings.opening")
    public static let settingsReturnOpens = L10n.tr("arc.settings.returnOpens")
    public static let settingsShowCompressed = L10n.tr("arc.settings.showCompressed")
    public static let settingsLibraries = L10n.tr("arc.settings.libraries")
}
