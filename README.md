# AFile Manager

A native two-pane file manager for macOS in the spirit of Norton Commander and Far Manager, written in
pure Swift and AppKit. No web views, no JavaScript, no network access beyond the SFTP connections you open
yourself, no background polling.

![AFile Manager](docs/afile-manager.png)

## Features

| Area | Feature | Keys / where |
|---|---|---|
| Panes | Two side-by-side panes with Name, Ext, Size and Modified columns; sort by any column; column widths and the divider are remembered | Click a header, **View › Sort by…**, header right-click menu |
| Panes | Tabs in each pane (Finder-style strip): new, close, reorder, move to the other pane, pin, overflow menu, drop files onto a tab | **⌘T**, **⌘W**, tab right-click menu, **» N** |
| Panes | Hidden files, optional file extensions in names (the Ext column hides itself) | **View** menu |
| Panes | Zebra rows like Finder's list view, in the plain list and in tree mode | Always on |
| Panes | Show as Tree, per tab: open folders in place with drawn guide lines and item counts, mark items in any open folder, copy them out side by side or keeping their folders, copy into the one folder chosen in the tree; open folders are remembered | **⌃⇧⌘L** (View, tab and empty-space right-click menus); **→** opens, **←** goes up to the parent folder, a click on the arrow opens or closes; **⌥→** / **⌥←** everything |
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
| Interface | Per-pane status bar: the item under the cursor (name, size, date, permissions) and the totals or selection | Bottom of each pane |
| Interface | Function key bar with a **⇧** layer, in native macOS colours | Bottom of the window |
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

Requires macOS 26 and Swift 6.2.

```sh
swift build          # debug build
swift test           # unit tests (BrowserCore)
scripts/bundle.sh    # release build → "build/AFile Manager.app" (ad-hoc signed)
```

## Project layout

- `Sources/BrowserCore` — pure logic, no AppKit, fully unit tested.
- `Sources/FileManagerApp` — the AppKit app.
- `Tests/BrowserCoreTests` — tests.
