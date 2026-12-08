import Foundation
import Testing
@testable import BrowserCore

/// 040 T002: the full screen's zoom (spec FR-002, FR-003, FR-010 – FR-014, FR-017): the steps, the slider's scale, the
/// viewport's clamping, centring and anchor, the keys, the modes, the strings.
@Suite struct RibbonZoomTests {
    @Test func stepsGoUpAndDownAndStopAtTheEnds() {
        #expect(RibbonZoom.step(from: 1, up: true) == 1.5)
        #expect(RibbonZoom.step(from: 1, up: false) == 0.75)
        #expect(RibbonZoom.step(from: 0.37, up: true) == 0.5, "from Fit's own percent")
        #expect(RibbonZoom.step(from: 0.37, up: false) == 1.0 / 3)
        #expect(RibbonZoom.step(from: 8, up: true) == 8)
        #expect(RibbonZoom.step(from: 0.25, up: false) == 0.25)
        #expect(RibbonZoom.step(from: 100, up: false) == 6, "out of range is clamped first")
    }

    @Test func theSliderIsLogarithmicAndRoundTrips() {
        #expect(RibbonZoom.sliderValue(for: 0.25) == 0)
        #expect(abs(RibbonZoom.sliderValue(for: 8) - 1) < 1e-9)
        #expect(abs(RibbonZoom.sliderValue(for: 1) - 0.4) < 1e-9, "100% sits at 2/5 of 25%…800%")
        for zoom in [0.25, 0.37, 1, 2.5, 8] {
            #expect(abs(RibbonZoom.zoom(forSlider: RibbonZoom.sliderValue(for: zoom)) - zoom) < 1e-9)
        }
        #expect(RibbonZoom.zoom(forSlider: -3) == 0.25 && RibbonZoom.zoom(forSlider: .nan) == 0.25)
        #expect(RibbonZoom.zoom(forSlider: 9) == 8)
    }

    @Test func fitNeverEnlargesPastTheLimit() {
        #expect(RibbonZoom.fit(natural: (4000, 3000), area: (1280, 800)) == 800.0 / 3000)
        #expect(RibbonZoom.fit(natural: (300, 200), area: (1280, 800)) == 1)
        #expect(RibbonZoom.fit(natural: (595, 842), area: (1280, 800), limit: .infinity) == 800.0 / 842)
        #expect(RibbonZoom.fit(natural: (0, 10), area: (1280, 800)) == 1)
    }

    @Test func modesAndTheNextItem() {
        #expect(RibbonZoomMode.fit.zoom(fit: 0.4) == 0.4)
        #expect(RibbonZoomMode.actualSize.zoom(fit: 0.4) == 1)
        #expect(RibbonZoomMode.zoom(20).zoom(fit: 0.4) == 8)
        #expect(RibbonZoomMode.zoom(2).afterMove == .fit)
        #expect(RibbonZoomMode.actualSize.afterMove == .actualSize)
        #expect(RibbonZoomMode.fit.afterMove == .fit)
    }

    @Test func aSmallerPictureStaysCentredAndCannotPan() {
        let place = RibbonViewport(natural: (300, 200), area: (1280, 800), zoom: 1)
        #expect(place.origin == (490, 300))
        #expect(!place.canPan)
        #expect(place.panned(dx: 500, dy: -500).origin == (490, 300))
    }

    @Test func aLargerPictureIsClampedToItsEdges() {
        let place = RibbonViewport(natural: (1000, 1000), area: (800, 600), zoom: 2)
        #expect(place.canPan)
        #expect(place.origin == (-600, -700), "centred to start")
        #expect(place.panned(dx: 10_000, dy: 10_000).origin == (0, 0), "never past the top-left edge")
        #expect(place.panned(dx: -10_000, dy: -10_000).origin == (-1200, -1400), "nor the bottom-right")
        // Larger on one axis only: that axis pans, the other stays centred.
        let wide = RibbonViewport(natural: (2000, 100), area: (800, 600), zoom: 1)
        #expect(wide.panned(dx: 300, dy: 300).origin == (-300, 250))
    }

    @Test func zoomingKeepsTheAnchorStill() {
        let place = RibbonViewport(natural: (1000, 1000), area: (800, 600), zoom: 1)
        let anchor = (x: 200.0, y: 150.0)
        // The picture point under the anchor before: (anchor - origin) / zoom.
        let before = ((anchor.x - place.origin.x) / place.zoom, (anchor.y - place.origin.y) / place.zoom)
        let zoomed = place.zoomed(to: 2, anchor: anchor)
        let after = ((anchor.x - zoomed.origin.x) / zoomed.zoom, (anchor.y - zoomed.origin.y) / zoomed.zoom)
        #expect(zoomed.zoom == 2)
        #expect(abs(before.0 - after.0) < 1e-9 && abs(before.1 - after.1) < 1e-9)
        // Zooming out below the area's size centres it again.
        let small = zoomed.zoomed(to: 0.25, anchor: anchor)
        #expect(small.origin == (275, 175))
    }

    func press(_ code: UInt16, _ characters: String, _ modifiers: KeyModifiers = []) -> KeyPress {
        KeyPress(keyCode: code, characters: characters, modifiers: modifiers, baseCharacters: characters)
    }

    @Test func zoomKeys() {
        #expect(RibbonFullScreenAction.action(for: press(24, "=")) == .zoomIn)
        #expect(RibbonFullScreenAction.action(for: press(24, "+", [.shift])) == .zoomIn)
        #expect(RibbonFullScreenAction.action(for: press(27, "-")) == .zoomOut)
        #expect(RibbonFullScreenAction.action(for: press(24, "=", [.command])) == .zoomIn)
        #expect(RibbonFullScreenAction.action(for: press(24, "+", [.command, .shift])) == .zoomIn)
        #expect(RibbonFullScreenAction.action(for: press(27, "-", [.command])) == .zoomOut)
        #expect(RibbonFullScreenAction.action(for: press(29, "0", [.command])) == .fit)
        #expect(RibbonFullScreenAction.action(for: press(29, "0")) == .fit)
        #expect(RibbonFullScreenAction.action(for: press(18, "1")) == .actualSize)
        #expect(RibbonFullScreenAction.action(for: press(27, "-", [.option])) == nil)
        #expect(RibbonFullScreenAction.action(for: press(3, "f", [.command, .option])) == .exit)
    }

    @Test func factsCarryThePageSize() {
        let facts = RibbonImageFacts(pageCount: 3, pageWidth: 595, pageHeight: 842)
        #expect(facts.pageWidth == 595 && facts.pageHeight == 842 && facts.pageCount == 3)
        #expect(RibbonRules.maxDocumentPixels < RibbonRules.maxPreviewPixels)
    }

    @Test func stringsInEveryLanguage() {
        let keys = ["ribbon.ax.zoom", "ribbon.zoomIn", "ribbon.zoomOut", "tip.ribbon.zoom", "tip.ribbon.zoomIn",
                    "tip.ribbon.zoomOut"]
        for language in ["en", "en-AU", "en-GB", "de", "es", "es-419", "fr", "ko", "nl", "pt-BR", "ru", "zh-Hans", "zh-Hant"] {
            for key in keys {
                let text = L10n.tr(key, language: language)
                #expect(!text.isEmpty && text != key, "\(language): \(key)")
            }
        }
        #expect(RibbonText.percent(2.5).contains("250"))
        #expect(RibbonText.zoomInTip.hasSuffix("+"))
    }
}
