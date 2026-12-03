import Foundation
import Testing
@testable import BrowserCore

/// 029 FR-005: Far's masks.
@Suite struct FileMaskTests {
    func mask(_ text: String) -> FileMask { FileMask(parsing: text) }

    @Test func semicolonsSeparateAndSpacesAreTrimmed() {
        let m = mask(" *.json ;*.yaml;  deploy* ")
        #expect(m.matches("a.json"))
        #expect(m.matches("config.yaml"))
        #expect(m.matches("deploy-scripts"))
        #expect(!m.matches("readme.md"))
        #expect(m.displayText == "*.json ;*.yaml;  deploy*")
    }

    @Test func pipeExcludes() {
        let m = mask("*.json|package*.json; *.lock.json")
        #expect(m.matches("tsconfig.json"))
        #expect(!m.matches("package.json"))
        #expect(!m.matches("package-lock.json"))
        #expect(!m.matches("x.lock.json"))
        #expect(m.displayText == "*.json")
        let onlyExclude = mask("|*.json")
        #expect(onlyExclude.matches("a.txt"))
        #expect(!onlyExclude.matches("a.json"))
    }

    @Test func noWildcardMeansContains() {
        let m = mask("deploy")
        #expect(m.matches("deploy"))
        #expect(m.matches("pre-deploy.sh"))
        #expect(m.matches("DEPLOYMENT"))
        #expect(!m.matches("depot"))
    }

    @Test func starDotStarMatchesEverythingAndStarDotMeansNoExtension() {
        #expect(mask("*.*").matches("Makefile"))
        #expect(mask("*.*").matchesAll)
        let noExt = mask("*.")
        #expect(noExt.matches("Makefile"))
        #expect(noExt.matches(".gitignore"))
        #expect(!noExt.matches("a.txt"))
    }

    @Test func emptyAndSeparatorOnlyMatchEverything() {
        for text in ["", "  ", ";;", " ; "] {
            #expect(mask(text).matchesAll)
            #expect(mask(text).matches("anything.bin"))
            #expect(mask(text).displayText == "*")
        }
    }

    @Test func caseIsIgnored() {
        #expect(mask("*.JSON").matches("a.json"))
        #expect(mask("readme*").matches("README.md"))
    }

    @Test func unicodeNormalizationIsIgnored() {
        let composed = "caf\u{E9}.txt"
        let decomposed = "cafe\u{301}.txt"
        #expect(mask(composed).matches(decomposed))
        #expect(mask(decomposed).matches(composed))
        #expect(mask("caf\u{E9}*").matches(decomposed))
    }

    @Test func questionMarkIsOneCharacter() {
        #expect(mask("a?.txt").matches("ab.txt"))
        #expect(!mask("a?.txt").matches("a.txt"))
        #expect(!mask("a?.txt").matches("abc.txt"))
    }

    @Test func selectionPatternStillUsesTheSameGlob() {
        #expect(SelectionPattern.matches("Report.PDF", pattern: "*.pdf"))
        #expect(!SelectionPattern.matches("report.pdf", pattern: ""))
        #expect(Glob.match(name: Array("abc"), pattern: Array("a*c")))
        #expect(!Glob.match(name: Array("abd"), pattern: Array("a*c")))
    }
}
