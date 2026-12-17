# AFile Manager

A native two-pane file manager for macOS in the spirit of Norton Commander and Far Manager, written in
pure Swift and AppKit. No web views, no JavaScript, no network access beyond the SFTP connections and network shares you open
yourself, no background polling.

![AFile Manager: a folder list on the left, Ribbon Mode on the right with a PDF previewed over the row of thumbnails](docs/afile-manager-ribbon.png)

## Features

| Area | Feature | Keys / where |
|---|---|---|
| Panes | Two side-by-side panes with Name, Ext, Size and Modified columns; sort by any column; column widths and the divider are remembered | Click a header, **View › Sort by…**, header right-click menu |
| Panes | Tabs in each pane (Finder-style strip): new, close, reorder, move to the other pane, pin, overflow menu, drop files onto a tab | **⌘T**, **⌘W**, tab right-click menu, **» N** |
| Panes | Hidden files, per tab (a new tab starts with the setting of the tab it came from); optional file extensions in names (the Ext column hides itself) | **⇧⌘.**; **View** menu |
| Panes | Pane commands in each pane's address row, for that pane's tab: Show Thumbnails, Show as Tree, Ribbon Mode, Get Info; a click never moves the keyboard | The thumbnails, tree, ribbon and ⓘ buttons next to **☆** |
| Panes | Zebra rows like Finder's list view, in the plain list and in tree mode | Always on |
| Panes | Show as Tree, per tab: open folders in place with drawn guide lines and item counts, keeping the Size and Modified columns, mark items in any open folder, copy them out side by side or keeping their folders, copy into the one folder chosen in the tree; open folders are remembered | **⌃⇧⌘L** (View, tab and empty-space right-click menus); **→** opens, **←** goes up to the parent folder, a click on the arrow opens or closes; **⌥→** / **⌥←** everything |
| Panes | Ribbon Mode, per tab: a large preview of the cursor item over a row of thumbnails of the whole folder, inside the tab (pictures, and documents such as PDFs with their page count); marks, F-keys, Return, quick search, drag and drop work as in the list; a full screen with the picture's details, Fit / 100%, a zoom slider (25–800%, sharp for pictures and PDFs, drag or scroll to move a zoomed picture) and the row of thumbnails | **⌃⇧⌘P** (View and tab menus, the ribbon button in the address row); **←** / **→** move; **⌥⌘F**, **⤢** or a double-click for full screen, **Esc** to leave, **0** / **1** Fit / 100%, **+** / **−** (or **⌘+** / **⌘−**) and pinch zoom, **⌘**-scroll zooms at the pointer, **R** hides the row |
| Navigation | Editable path field with shell-like completion | Click the path, **⇧⌘G** or **⌘L**; **Tab** completes |
| Navigation | Quick search (Far's Fast Find) with `*` and `?` wildcards | Hold **⌥** and type; **⌃↩** / **⌘G** next match |
| Navigation | Find File (Far's Alt+F7): files and folders by name masks and text, results you can open, view or turn into a panel tab | **⌘F** or **⌥F7** (fn ⌥F7 on a Mac keyboard), Edit › Find File… |
| Navigation | Location menu: home and standard folders, volumes, cloud drives, favourites | **⌥F1** / **⌥F2**, button at the start of the tab strip |
| Navigation | Shared favourites bar | Click: focused pane, **⌥**-click: other pane; **☆** adds the current folder |
| Navigation | Git awareness: a tab inside a repository shows its branch (or commit) next to the name | Automatic |
| Navigation | Cloud drives (Google Drive, iCloud Drive, Dropbox, OneDrive…) with friendly names and online-only badges; browsing never downloads | Location menu, **Go › Cloud Storage** |
| Files | Copy | **F5** |
| Files | Move, with a **Copy** choice in the same dialog (hold **⌥** to make it the default), also for drag and drop | **F6** |
| Files | Rename | **⇧F6** |
| Files | New folder, new file | **F7**, **⇧F4** |
| Files | Move to Trash, delete permanently, with confirmations; online-only cloud files are deleted in place | **F8**, **⇧F8** |
| Files | Drag and drop between panes and with other apps (move on the same volume, copy otherwise) | Mouse |
| Files | Multi-selection: mark, select by pattern, invert, select same kind | **Space**, **Select** menu |
| Files | Context menus: Open With, Show in Finder, Copy path, Share… | Right-click |
| Servers | SFTP server tabs over the system `ssh`/`sftp` (one shared sign-in per server) | **⇧⌘K** Connections |
| Servers | Right-click menu on server tabs, each item mirroring its key: view, edit (each save uploads), download to the other pane or a chosen folder, move, duplicate on the server, rename, new folder / file / link, permissions, size, copy path or `user@host:/path`, delete permanently | Right-click; **F3** **F4** **F5** **F6** **⇧F5** **⇧F6** **F7** **⇧F4** **⌥F6** **⌘I** **⌥F3** **⌥⌘C** **F8** |
| Servers | Upload files copied in Finder; SSH terminal window in the server folder; insert `user@host:/path` into the command line | **⌘V**, **⌥⌘T**, **⌃F** |
| View & edit | Built-in viewer and editor that replace the panes (Norton Commander style), native syntax colouring, hex view, wrap, find | **F3**, **F4**; **F6** switches between them |
| View & edit | Info and Quick View panels (Far style) for the item under the cursor in the other pane | **View** menu |
| Command line | Real embedded terminal (zsh/bash), expandable; the shell follows the active pane (Far's path model) | **⌃↑** / **⌃↓**, **⌃O** hides the panes |
| Command line | Terminal themes | **Settings › Terminal** |
| Interface | 22 colour themes for the window and the file list: System Light and Dark, Paper, Solarized, Nord, Dracula, Tokyo Night, Catppuccin and more, Nord and Tokyo Night with a light file list, and retro themes (Far blue, amber, green phosphor) with a monospaced list; one theme for light and one for dark, or always the same | **Settings › Appearance** |
| Interface | Per-pane status bar: the item under the cursor (name, size, date, permissions) and the totals or selection | Bottom of each pane |
| Interface | Function key bar with a **⇧** layer, in native macOS colours | Bottom of the window |
| Interface | Settings from the window's title bar | The gear at the title bar's right end, or **⌘,** |
| Interface | Tooltips on every button, field and key: what it does and its shortcut | Hover |
| Interface | Session restore: tabs, paths, sizes and other UI state survive restarts | **Settings › General** |
| Interface | 13 languages: English (US, UK, Australia), Deutsch, Español (Spain, Latin America), Français, 한국어, Nederlands, Português (Brasil), Русский, 简体中文, 繁體中文 | **Settings › General › Language** |

## Inspiration

AFile Manager stands on the shoulders of the orthodox file managers:

- **Norton Commander** (1986) — the two-pane layout, the function key bar along the bottom, and F3/F4
  viewers and editors that take over the screen.
- **Far Manager** — the embedded command line that follows the active panel, Fast Find with Alt+letters,
  the Info and Quick View panels, and the Alt+F1/F2 drive menus.
- **Windows Commander / Total Commander** — tabs in each pane, the favourite-folders bar and keyboard-driven
  file operations.
- **Midnight Commander** — proof that the commander style lives on, at home in a terminal.
- **Finder** — native macOS behaviour: tabs, Go to Folder (⇧⌘G), Trash, Quick Look and cloud drives.

## Building

### Requirements

- macOS 26 or later.
- Xcode 26 or later (Swift 6.2+), selected with `xcode-select` (`xcode-select -p` should print a path inside
  `Xcode.app`). The Command Line Tools alone are not enough for the tests, which use Swift Testing.
- Archives (spec 050) use open-source libraries compiled into the app: libarchive, zstd, lz4, xz and the LZMA SDK.
  `scripts/archive-libs.sh` downloads their sources (checked against SHA-256 sums), builds them as static libraries and
  writes `Vendor/ArchiveKit.xcframework` and `Vendor/Licenses/` (not checked in). Run it once before the first build.
  Nothing else is needed; there are no helper programs.

### Build, test and run

```sh
scripts/archive-libs.sh              # once: the archive libraries into Vendor/
swift build                          # debug build
swift test                           # all tests: logic (BrowserCore) and offscreen AppKit tests (FileManagerApp)
scripts/bundle.sh                    # release build → "build/AFile Manager.app" (ad-hoc signed)
open "build/AFile Manager.app"       # run it
```

`scripts/bundle.sh` builds the release binary, assembles the app bundle (Info.plist, icon, the string tables of all
13 languages, the archive libraries' licences in `Contents/Resources/Licenses`), signs it ad hoc and verifies the signature. A few timing tests (`PerformanceTests`,
`FolderWatcherTests`) can fail on a busy machine; they pass when run alone, e.g.
`swift test --filter PerformanceTests`.

## Building an installation package

Run `scripts/bundle.sh` first; everything below starts from `build/AFile Manager.app` and writes into `build/`
(ignored by git). The version in the file names comes from `CFBundleShortVersionString` in `Support/Info.plist`:

```sh
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)
```

### Disk image (.dmg): drag to Applications

```sh
rm -rf build/dmg && mkdir build/dmg
ditto "build/AFile Manager.app" "build/dmg/AFile Manager.app"   # ditto keeps the signature intact
ln -s /Applications build/dmg/Applications
hdiutil create -volname "AFile Manager" -srcfolder build/dmg -ov -format UDZO "build/AFile-Manager-$VERSION.dmg"
hdiutil verify "build/AFile-Manager-$VERSION.dmg"
```

Opening the image shows the app next to an Applications shortcut; dragging the app onto it installs it.

### Installer package (.pkg): installs into /Applications

```sh
pkgbuild --component "build/AFile Manager.app" \
         --install-location /Applications \
         --identifier local.filemanager.FileManager \
         --version "$VERSION" \
         "build/AFile-Manager-$VERSION.pkg"
pkgutil --payload-files "build/AFile-Manager-$VERSION.pkg" | head    # check what it installs
```

Double-click the package to run Installer, or install from the terminal with
`sudo installer -pkg "build/AFile-Manager-$VERSION.pkg" -target /`. Before a new release, raise
`CFBundleShortVersionString` (and `CFBundleVersion`) in `Support/Info.plist` so Installer treats it as an upgrade.

### Signing for other Macs

The bundle is signed ad hoc, which is enough on the Mac that built it. On another Mac, Gatekeeper blocks a
downloaded app or package that is not signed with a Developer ID and notarized: the first launch is refused, and the
user can allow it once in **System Settings › Privacy & Security › Open Anyway**.

To distribute it properly you need an Apple Developer account with a *Developer ID Application* and a
*Developer ID Installer* certificate. Sign the app (instead of the ad-hoc signature), build the package or disk image
from it, then notarize and staple:

```sh
codesign --force --options runtime --timestamp \
         --sign "Developer ID Application: Your Name (TEAMID)" "build/AFile Manager.app"

# .pkg: sign it while building (add to the pkgbuild command above)
#   --sign "Developer ID Installer: Your Name (TEAMID)"
# .dmg: sign the image after hdiutil create
codesign --sign "Developer ID Application: Your Name (TEAMID)" "build/AFile-Manager-$VERSION.dmg"

# Once: store credentials for notarytool (an app-specific password from appleid.apple.com)
xcrun notarytool store-credentials afile-notary --apple-id you@example.com --team-id TEAMID

xcrun notarytool submit "build/AFile-Manager-$VERSION.pkg" --keychain-profile afile-notary --wait
xcrun stapler staple "build/AFile-Manager-$VERSION.pkg"    # the same two steps for the .dmg
```

## Project layout

- `Sources/BrowserCore` — pure logic, no AppKit, fully unit tested; also the string tables of all languages.
- `Sources/FileManagerApp` — the AppKit app.
- `Tests/BrowserCoreTests` — logic tests.
- `Tests/FileManagerAppTests` — offscreen AppKit tests of windows, menus, dialogs and keys (nothing is shown on
  screen).
- `Tests/SSHTestSupport` — helpers for the SFTP tests: a throwaway `sshd` on 127.0.0.1 and a fake `ssh`/`sftp`.
- `Support` — `Info.plist`, the app icon and the translated Info.plist strings.
- `scripts/bundle.sh` — builds the app bundle; `scripts/make_icon.swift` — draws the icon.
