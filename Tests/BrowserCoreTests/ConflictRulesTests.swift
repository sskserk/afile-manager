import Foundation
import Testing
@testable import BrowserCore

@Suite struct ConflictRulesTests {
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)

    func file(_ size: Int64?, _ date: Date?) -> ItemFacts { ItemFacts(kind: .file, size: size, modified: date) }
    let folder = ItemFacts(kind: .folder, size: nil, modified: nil)

    @Test func shapes() {
        #expect(ClashShape.of(incoming: .file, existing: .file) == .sameKind)
        #expect(ClashShape.of(incoming: .link, existing: .file) == .sameKind)
        #expect(ClashShape.of(incoming: .file, existing: .link) == .sameKind)
        #expect(ClashShape.of(incoming: .folder, existing: .folder) == nil)
        #expect(ClashShape.of(incoming: .folder, existing: .link) == .crossKind)
        #expect(ClashShape.of(incoming: .link, existing: .folder) == .crossKind)
    }

    @Test func plainPolicies() {
        let a = file(1, old), b = file(2, new)
        #expect(ConflictRules(policy: .ask).decide(shape: .sameKind, existing: a, incoming: b) == .ask)
        #expect(ConflictRules(policy: .skip).decide(shape: .sameKind, existing: a, incoming: b) == .resolved(.skip))
        #expect(ConflictRules(policy: .overwrite).decide(shape: .sameKind, existing: a, incoming: b) == .resolved(.overwrite))
        #expect(ConflictRules(policy: .rename).decide(shape: .sameKind, existing: a, incoming: b) == .resolved(.rename))
    }

    @Test func conditionalPoliciesAreStrict() {
        let smaller = ConflictRules(policy: .overwriteSmaller)
        #expect(smaller.decide(shape: .sameKind, existing: file(1, nil), incoming: file(2, nil)) == .resolved(.overwrite))
        #expect(smaller.decide(shape: .sameKind, existing: file(2, nil), incoming: file(2, nil)) == .resolved(.skip))
        #expect(smaller.decide(shape: .sameKind, existing: file(3, nil), incoming: file(2, nil)) == .resolved(.skip))
        #expect(smaller.decide(shape: .sameKind, existing: file(nil, nil), incoming: file(2, nil)) == .resolved(.skip))
        let older = ConflictRules(policy: .overwriteOlder)
        #expect(older.decide(shape: .sameKind, existing: file(9, old), incoming: file(1, new)) == .resolved(.overwrite))
        #expect(older.decide(shape: .sameKind, existing: file(9, new), incoming: file(1, new)) == .resolved(.skip))
        #expect(older.decide(shape: .sameKind, existing: file(9, new), incoming: file(1, old)) == .resolved(.skip))
        #expect(older.decide(shape: .sameKind, existing: file(9, nil), incoming: file(1, new)) == .resolved(.skip))
    }

    @Test func crossKindIsNeverReplaced() {
        for policy in [ConflictPolicy.overwrite, .overwriteSmaller, .overwriteOlder, .skip] {
            #expect(ConflictRules(policy: policy).decide(shape: .crossKind, existing: folder, incoming: file(5, new))
                == .resolved(.skip))
        }
        #expect(ConflictRules(policy: .ask).decide(shape: .crossKind, existing: folder, incoming: file(5, new)) == .ask)
        #expect(ConflictRules(policy: .rename).decide(shape: .crossKind, existing: folder, incoming: file(5, new)) == .resolved(.rename))
    }

    @Test func allAnswersLatchPerShape() {
        var rules = ConflictRules(policy: .ask)
        let a = file(1, old), b = file(2, new)
        #expect(rules.apply(.overwrite, shape: .sameKind, existing: a, incoming: b) == .overwrite)
        #expect(rules.decide(shape: .sameKind, existing: a, incoming: b) == .ask) // a single answer does not latch
        #expect(rules.apply(.overwriteAll, shape: .sameKind, existing: a, incoming: b) == .overwrite)
        #expect(rules.decide(shape: .sameKind, existing: a, incoming: b) == .resolved(.overwrite))
        // A same-kind Overwrite all never replaces across kinds: it reduces to Skip.
        #expect(rules.decide(shape: .crossKind, existing: folder, incoming: b) == .resolved(.skip))
    }

    @Test func conditionalAllReChecksEachClash() {
        var rules = ConflictRules(policy: .ask)
        #expect(rules.apply(.overwriteAllSmaller, shape: .sameKind, existing: file(5, nil), incoming: file(2, nil)) == .skip)
        #expect(rules.decide(shape: .sameKind, existing: file(1, nil), incoming: file(2, nil)) == .resolved(.overwrite))
        #expect(rules.decide(shape: .sameKind, existing: file(3, nil), incoming: file(2, nil)) == .resolved(.skip))
    }

    @Test func crossKindAllSpreadsToSameKindWhenUnanswered() {
        var rules = ConflictRules(policy: .ask)
        #expect(rules.apply(.renameAll, shape: .crossKind, existing: folder, incoming: file(1, nil)) == .rename)
        #expect(rules.decide(shape: .sameKind, existing: file(1, nil), incoming: file(1, nil)) == .resolved(.rename))
        #expect(rules.decide(shape: .crossKind, existing: folder, incoming: file(1, nil)) == .resolved(.rename))
    }

    @Test func cancelAndUnofferedAnswers() {
        var rules = ConflictRules(policy: .ask)
        #expect(rules.apply(.cancel, shape: .sameKind, existing: file(1, nil), incoming: file(1, nil)) == nil)
        #expect(rules.apply(.overwrite, shape: .crossKind, existing: folder, incoming: file(1, nil)) == .skip)
    }

    @Test func promptAnswersAndLetters() {
        #expect(ConflictAnswer.offered(for: .sameKind) == ConflictAnswer.allCases)
        #expect(ConflictAnswer.offered(for: .crossKind) == [.skip, .skipAll, .rename, .renameAll, .cancel])
        #expect(ConflictAnswer.allCases.compactMap(\.letter) == ["S", "K", "R", "N", "O", "A", "M", "L"])
        #expect(ConflictAnswer.cancel.letter == nil)
        #expect(CopyText.buttonTitle(.skipAll) == "Skip all (K)")
        #expect(CopyText.buttonTitle(.cancel) == "Cancel")
    }

    // MARK: - Names

    @Test func numberedNames() {
        #expect(UniqueName.numberedName(base: "photo", ext: "jpg", counter: 0) == "photo.jpg")
        #expect(UniqueName.numberedName(base: "photo", ext: "jpg", counter: 2) == "photo (2).jpg")
        #expect(UniqueName.numberedName(base: "notes", ext: nil, counter: 1) == "notes (1)")
    }

    @Test func sequences() {
        #expect(UniqueName.splitSequence("photo (1)") == ("photo", 2))
        #expect(UniqueName.splitSequence("photo (007)") == ("photo", 8))
        #expect(UniqueName.splitSequence("photo(1)") == ("photo(1)", 1))
        #expect(UniqueName.splitSequence("Report (final)") == ("Report (final)", 1))
        #expect(UniqueName.splitSequence("photo (+1)") == ("photo (+1)", 1))
        #expect(UniqueName.splitSequence("photo ()") == ("photo ()", 1))
    }

    @Test func splitKeepsExtensionsForFilesOnly() {
        #expect(UniqueName.split(name: "a.tar.gz", isFolder: false) == ("a.tar", "gz"))
        #expect(UniqueName.split(name: ".bashrc", isFolder: false) == (".bashrc", nil))
        #expect(UniqueName.split(name: "trailing.", isFolder: false) == ("trailing.", nil))
        #expect(UniqueName.split(name: "my.dir", isFolder: true) == ("my.dir", nil))
    }

    @Test func firstFreeSkipsTakenNamesIncludingDanglingLinks() throws {
        let tree = try TempTree()
        try tree.file("a.txt")
        try tree.file("a (1).txt")
        try tree.link("a (2).txt", to: "nowhere")
        #expect(UniqueName.firstFree(for: "a.txt", isFolder: false, in: tree.root).lastPathComponent == "a (3).txt")
        try tree.file("b (4).txt")
        #expect(UniqueName.firstFree(for: "b (4).txt", isFolder: false, in: tree.root).lastPathComponent == "b (5).txt")
        try tree.folder("my.dir")
        #expect(UniqueName.firstFree(for: "my.dir", isFolder: true, in: tree.root).lastPathComponent == "my.dir (1)")
    }
}
