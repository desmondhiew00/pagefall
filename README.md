<p align="center">
  <img src="Icon/icon.png" width="160" alt="PageFall icon">
</p>

<h1 align="center">PageFall</h1>

<p align="center">
  A lightweight native macOS reader for manga, manhwa and webtoons. Pages fall in one continuous vertical scroll.
</p>

---

PageFall opens a folder of images or a `.cbz`/`.zip` archive and shows every page in one smooth vertical strip. It's written in Swift with AppKit, has no dependencies, and the whole app is a few hundred KB.

## Features

**Reading**
- Infinite vertical scroll: pages stack top to bottom with no gaps.
- Pinch to zoom (1×–8×), or ⌘= / ⌘- / ⌘0.
- Fit Width or Fit Height, plus a max page width slider. The page column is always centered.
- Natural sort by file name (`2` comes before `10`).
- Page number overlay that fades out; shown in full screen by default (Settings → Page number: Off / Full Screen Only / Always).

**Library**
- Opens a folder, a single image (starts at that image), or a `.cbz`/`.zip` archive.
- Series folders: open a folder of chapters (subfolders and/or archives) and PageFall continues from the last chapter you read.
- Next and previous chapter, plus automatic continue when you scroll past the end of a chapter.
- Remembers your position in every chapter and reopens the last one at launch.
- Open Recent (last 10).

**Windows**
- Every folder or archive opens in its own window, each with its own chapter, position, zoom and sidebar.
- Switch windows with ⌘\` or the Window menu. Use Window → Merge All Windows to read in tabs.
- Opening something that's already open brings its window forward instead of duplicating it.
- The windows you had open are restored at the next launch.

**Navigation**
- Thumbnail sidebar that follows the current page; click a thumbnail to jump.
- Go to Page (⌘G).
- Keyboard-first: page, image and chapter jumps (see [Keyboard shortcuts](#keyboard-shortcuts)).
- Adjustable scroll speed (0.5×–3×) for trackpad, mouse wheel and arrow keys.

**Performance**
- Folders and archives load in the background, so the window never freezes.
- Only image dimensions are read up front; pages decode off the main thread, nearest page first.
- Blurry thumbnail placeholders while full pages decode, so no blank pages when scrolling fast.
- Only pages near the viewport stay in memory.
- Pages are drawn by the GPU, which keeps scrolling smooth on ProMotion (120 Hz) displays.

**Formats**
- Images: anything macOS ImageIO decodes, including PNG, JPEG, WebP, HEIC, GIF (first frame), TIFF and BMP.
- Archives: `.cbz` and `.zip`. Pages can sit in subfolders inside the archive, and macOS `__MACOSX` metadata is ignored.

## Download

1. Download the latest `PageFall-x.y.z.zip` from [Releases](https://github.com/desmondhiew00/pagefall/releases/latest).
2. Unzip it and drag **PageFall.app** into **Applications**.
3. Approve the first launch (below). After that it opens like any other app.

Runs on macOS 13 Ventura or later, on Apple Silicon and Intel.

### First launch

PageFall isn't notarized by Apple (that requires a paid developer account), so macOS asks you to approve it once.

**macOS 15 Sequoia and later**
1. Open PageFall. macOS says it can't verify the app; click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to "PageFall was blocked".
3. Confirm with your password and click **Open**.

**macOS 13 Ventura / 14 Sonoma**
- Right-click PageFall in Applications → **Open** → **Open**.

**Or, in Terminal** (any version, skips the prompt):

```sh
xattr -dr com.apple.quarantine /Applications/PageFall.app
```

## Build from source

Requires Xcode Command Line Tools with Swift 5.9 or later (`xcode-select --install`).

```sh
git clone https://github.com/desmondhiew00/pagefall.git
cd pagefall
make install      # build and install to /Applications
```

| Command | What it does |
|---|---|
| `make` / `make app` | Release build for this Mac, ad-hoc signed → `build/PageFall.app` |
| `make run` | Build and launch from `build/` |
| `make install` | Build, quit the running copy, replace `/Applications/PageFall.app` |
| `make uninstall` | Remove `/Applications/PageFall.app` (settings and cache are kept) |
| `make dist VERSION=x.y.z` | Universal (Apple Silicon + Intel) build, zipped → `dist/PageFall-x.y.z.zip` (needs full Xcode) |
| `make icon` | Redraw `Icon/AppIcon.icns` and `Icon/icon.png` from `Icon/make-icon.swift` |
| `make clean` | Delete build output |

To update after pulling changes, run `make install` again. Apps you build yourself aren't quarantined, so no approval step is needed.

### Publishing a release

Push a version tag; GitHub Actions builds the universal app and publishes the zip and its SHA-256 checksum as a release:

```sh
git tag v1.0.0
git push origin v1.0.0
```

## Usage

Open content in any of these ways:
- **File → Open…** (⌘O): choose a folder, a `.cbz`/`.zip`, or an image.
- Drop a folder or archive on the Dock icon.
- Finder: right-click → **Open With → PageFall**.
- Command line: `build/PageFall.app/Contents/MacOS/PageFall <path>`

A typical series layout that PageFall understands:

```
My Series/
├── Chapter 001/        ← folder of images
├── Chapter 002.cbz     ← or archives
├── Chapter 003.cbz
└── ...
```

Open `My Series/` to continue reading, or open any chapter directly. Open several to read them side by side in separate windows or tabs. Chapters are sorted naturally, and folders without images are skipped.

## Keyboard shortcuts

| Key | Action |
|---|---|
| Space / ⇧Space | Scroll down / up one screen |
| ↓ / ↑ | Scroll a step (scaled by scroll speed) |
| → / ← | Next / previous image (← jumps to the top of the current image first) |
| Page Down / Page Up | Scroll one screen |
| Home / End | Start / end of chapter |
| `]` / `[` or ⌘] / ⌘[ | Next / previous chapter |
| Space, ↓, → or Page Down at the end of a chapter | Continue to the next chapter |
| ⌘G | Go to page |
| ⌘1 / ⌘2 | Fit Width / Fit Height |
| ⌘= / ⌘- / ⌘0 | Zoom in / out / actual size |
| `T` or ⌃⌘S | Toggle thumbnail sidebar |
| `F` or ⌃⌘F | Toggle full screen |
| Esc | Leave full screen |
| ⌘, | Settings |
| ⌘O | Open (each choice opens in its own window) |
| ⌘\` / ⇧⌘\` | Next / previous window |
| ⌘M / ⌘H / ⌘W / ⌘Q | Minimize / Hide / Close / Quit |

## Settings

Open **PageFall → Settings…** (⌘,):

| Setting | Options |
|---|---|
| Page fit | Fit Width / Fit Height |
| Max page width | 30–100% of the window |
| Scroll speed | 0.5×, 0.75×, 1×, 1.5×, 2×, 3× |
| Page number | Off / Full Screen Only (default) / Always |
| Thumbnail sidebar | On / off |

## Where data lives

| What | Where |
|---|---|
| Settings, recents, reading positions | `~/Library/Preferences/com.hiewdesmond.pagefall.plist` |
| Extracted archives (most recent 20 kept) | `~/Library/Caches/PageFall/` |

To reset everything:

```sh
defaults delete com.hiewdesmond.pagefall
rm -rf ~/Library/Caches/PageFall
```

## Project structure

```
.
├── Sources/PageFall/main.swift   # the whole app: model, library, views, menus
├── LICENSE                       # MIT
├── Info.plist                    # bundle metadata, document types (.cbz/.zip, folders, images)
├── Package.swift                 # Swift Package Manager manifest
├── Makefile                      # app / run / install / uninstall / dist / icon / clean
├── .github/workflows/release.yml # tag v* → build + publish GitHub Release
└── Icon/
    ├── make-icon.swift           # draws the app icon with CoreGraphics (`make icon`)
    ├── AppIcon.icns              # bundled icon
    └── icon.png                  # 512 px preview
```

## Known limitations

- No `.cbr`/`.rar`/`.cb7` support (macOS has no built-in RAR decoder).
- Animated GIF and WebP show only the first frame.
- Very tall webtoon strips (over 16384 px) are downscaled to fit GPU texture limits.
- File names inside some older Japanese-encoded zips may extract garbled, which can affect page order.
- Folders aren't watched for changes; reopen a chapter to pick up new pages.

## License

[MIT](LICENSE) © 2026 Desmond Hiew
