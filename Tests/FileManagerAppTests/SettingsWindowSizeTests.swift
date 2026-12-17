import AppKit
@testable import BrowserCore
@testable import FileManagerApp
import Testing

/// The Settings window keeps one size whichever pane is shown, in every language the app ships: the largest pane's
/// size, measured when the window is made. Before, each pane asked for its own size and Archives for none, so the
/// window changed size from pane to pane, and Archives kept whatever size the pane before it left.
@MainActor
@Suite("Settings window size")
struct SettingsWindowSizeTests {
    init() { TestApp.start() }

    nonisolated static let languages = ["en", "en-AU", "en-GB", "de", "es", "es-419", "fr", "ko", "nl", "pt-BR", "ru", "zh-Hans",
                            "zh-Hant"]

    @Test(arguments: languages)
    func oneSizeForEveryPane(_ language: String) throws {
        let state = try TempFolder()
        try L10n.$languageOverride.withValue(language) {
            let favorites = FavoritesBook(list: FavoriteList(),
                                          store: FileSessionStore(folder: state.url, fileName: "favorites.json"))
            let controller = SettingsWindowController(
                saver: SessionSaver(store: FileSessionStore(folder: state.url), enabled: false), favorites: favorites)
            defer { controller.close() }
            let window = try #require(controller.window)
            let tabs = try #require(controller.contentViewController as? SettingsTabsController)
            let size = tabs.paneSize
            func content() -> NSSize { window.contentRect(forFrameRect: window.frame).size }

            // The panes are in this language (the tab's own label), so what was measured is what this language shows.
            #expect(tabs.tabViewItems[0].label == L10n.tr("settings.general", language: language))
            #expect(size.width > 0 && size.height > 0)
            #expect(content() == size, "\(language): the window opens at the panes' size")

            for index in [0, 1, 2, 3, 0, 3, 1, 2, 0] {
                tabs.selectedTabViewItemIndex = index
                let item = tabs.tabViewItems[index]
                let pane = try #require(item.viewController)
                #expect(pane.preferredContentSize == size, "\(language) › \(item.label): asks for the one size")
                #expect(content() == size, "\(language) › \(item.label): the window keeps its size")
                // Nothing is cut off: the pane's own content fits inside the shared size.
                let host = pane.view
                host.layoutSubtreeIfNeeded()
                let inner = try #require(host.subviews.first)
                #expect(inner.fittingSize.width <= size.width && inner.fittingSize.height <= size.height,
                        "\(language) › \(item.label): \(inner.fittingSize) fits in \(size)")
                #expect(host.bounds.contains(inner.frame), "\(language) › \(item.label): laid out inside the window")
            }
            print("settings size \(language): \(Int(size.width)) × \(Int(size.height))")
        }
    }
}
