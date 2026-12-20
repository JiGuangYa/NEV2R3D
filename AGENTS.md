# NEV2R3D

macOS utility that converts Nikon .NEV files to .R3D format for DaVinci Resolve RED workflow.

**This is NOT a format transcoding app.** The operation is: copy file to output directory with `.R3D` extension. DaVinci Resolve reads Nikon Z6III NEV data through its RED pipeline when the extension is `.R3D`.

## Tech Stack

- **Language**: Swift 6.0 (strict concurrency)
- **UI**: SwiftUI, macOS 26+ (Tahoe) with Liquid Glass
- **Build**: Swift Package Manager (no Xcode project)
- **Dependencies**: None — pure Apple frameworks only
- **Distribution**: Ad-hoc signed .app bundle via `scripts/package_release.sh`, downloaded as an installer disk image (`scripts/make-dmg.sh`); installed copies update themselves from apps.jiguang.fun (`scripts/publish_update.sh`)

## Architecture

### Targets

| Target | Type | Purpose |
|--------|------|---------|
| `NEV2R3D` | executableTarget | App entry point only — `NEV2R3DApp.swift` |
| `NEV2R3DKit` | target (library) | All models, services, views, and localization |

`NEV2R3D` depends on `NEV2R3DKit`. All substantive code lives in `NEV2R3DKit`.

### Pattern: MVVM-lite

- **Models** → plain data types in `Models/`
- **Services** → stateless operations in `Services/`
- **Controller** → `ConversionController` (`@Observable`) owns state and orchestrates conversions
- **Views** → SwiftUI views in `Views/`, driven by `ConversionController`

### File Structure

```
NEV2R3D/
├── AGENTS.md                  # project guide; CLAUDE.md only imports it
├── CLAUDE.md
├── Package.swift
├── Artwork/
│   └── AppIcon.png            # 1024 × 1024 app icon master
├── Localization/
│   └── supported_localizations.txt
├── docs/
│   └── LUT-preview.md
├── packaging/dmg/            # installer window: layout.json, background.tiff, DS_Store, install guide
├── scripts/
│   ├── package_release.sh
│   ├── make-dmg.sh            # wraps the app in the installer disk image
│   ├── dmg-layout.sh          # re-records packaging/dmg/ (needs Finder; rarely)
│   ├── dmg-background.swift   # draws the window background
│   ├── dmg-ds-store.py        # writes the Finder window layout
│   ├── publish_update.sh      # uploads the signed update and the disk image to the update server
│   └── update_signing.swift   # Ed25519 update-signing key in the login keychain
├── Sources/
│   ├── NEV2R3D/
│   │   └── NEV2R3DApp.swift
│   └── NEV2R3DKit/
│       ├── Resources/
│       │   ├── en.lproj/Localizable.strings
│       │   └── zh-Hans.lproj/Localizable.strings
│       ├── Models/
│       │   ├── ConversionItem.swift
│       │   ├── ConversionProgress.swift
│       │   ├── OutputLayout.swift
│       │   ├── StoragePreflight.swift
│       │   ├── UpdateManifest.swift
│       │   └── VideoItem.swift
│       ├── Services/
│       │   ├── CompletionNotifier.swift
│       │   ├── ConversionManifestWriter.swift
│       │   ├── CubeLUT.swift
│       │   ├── FileConverter.swift
│       │   ├── FileScanner.swift
│       │   ├── LUTVideoComposition.swift
│       │   ├── UpdateInstaller.swift
│       │   ├── VideoPreviewResolver.swift
│       │   ├── VideoScanner.swift
│       │   └── VideoThumbnailProvider.swift
│       ├── Views/
│       │   ├── MainView.swift           # window toolbar, 转换 / 媒体 picker
│       │   ├── ConversionView.swift     # convert page, floating glass bar, options popover
│       │   ├── FileListView.swift       # file Table
│       │   ├── FileImport.swift         # open panels, window-wide drop target
│       │   ├── MediaBrowserView.swift   # media split view and player
│       │   ├── LUTLibraryView.swift     # LUT toolbar controls, picker, library sheet
│       │   ├── QuitConfirmation.swift
│       │   └── UpdateBanner.swift       # update-ready banner and update alerts
│       ├── CardMonitor.swift            # memory-card detection, inspection and eject
│       ├── ConversionController.swift
│       ├── LUTLibraryController.swift
│       ├── MediaBrowserController.swift
│       ├── UpdateController.swift       # update checks, download, install on quit / restart
│       └── Localization.swift
└── Tests/
    └── NEV2R3DKitTests/
        ├── ConversionTests.swift
        ├── LUTTests.swift
        ├── ThumbnailTests.swift
        └── UpdateTests.swift
```

## Data Models

### ConversionItem

```swift
struct ConversionItem: Identifiable, Sendable {
    let id: UUID
    let sourceURL: URL           // original .NEV file path
    var outputURL: URL           // target .R3D file path (computed from sourceURL + output dir)
    var status: ConversionStatus
    var fileSize: Int64          // bytes, for display and progress
    var errorMessage: String?
    var sha256: String?          // of the verified output, written to the manifest
}
```

### ConversionStatus

```swift
enum ConversionStatus: Sendable {
    case pending        // queued, not started
    case converting     // copy in progress
    case completed      // done
    case skipped        // output file already exists
    case failed         // error during copy
}
```

## Services

### FileScanner

Scans input for .NEV files.

```swift
enum FileScanner {
    /// Given a list of URLs (files or directories), return every .NEV file with its size,
    /// volume name and creation date (used by the output layouts).
    /// Directories are scanned recursively; hidden files are skipped.
    /// Match case-insensitively: .nev, .NEV, .Nev all qualify.
    /// Never accept .NEF — that is Nikon's still-photo RAW, not video.
    static func scanFiles(urls: [URL]) -> [ScannedFile]
}
```

### FileConverter

Performs the actual file copy + rename.

```swift
enum FileConverter {
    /// Copy source to outputURL (extension .R3D). Returns the output URL and, when verifying,
    /// the contents' SHA-256.
    /// Throws if:
    ///   - source file doesn't exist
    ///   - output directory doesn't exist or isn't writable
    ///   - copy or verification fails (disk full, permissions, mismatch, cancellation…)
    /// Never overwrites unless `overwrite` is set (the old file then goes to the Trash).
    static func convert(source: URL, outputURL: URL, outputRootDirectory: URL, verify: Bool,
                        overwrite: Bool, progress: ProgressHandler?) throws -> ConvertedFile
}
```

Implementation: `copyfile(3)` with `COPYFILE_CLONE` (instant APFS clone on the same volume, regular copy otherwise) — the file content is identical, only the extension changes. The copy goes to a hidden `.<name>.R3D.nev2r3d-partial` file next to the output, which is fsynced, verified, then renamed, so an interrupted or failed copy never leaves a file under the final `.R3D` name. The copy callback checks `Task.isCancelled`, so cancelling stops a copy mid-file. Verification compares sizes and, unless the copy was a clone, the full contents byte for byte, hashing them with SHA-256 on the way; for a clone the source is read once just for the hash.

### ConversionController

```swift
@MainActor
@Observable
final class ConversionController {
    var items: [ConversionItem] = []
    var outputDirectory: URL?                      // user-selected output dir
    private(set) var backupDirectory: URL?         // optional second destination
    var skipExisting: Bool                         // skip if .R3D already exists
    var outputLayout: OutputLayout                 // preserveStructure, flat, byCard, byDate
    var isConverting: Bool = false
    var progress: ConversionProgress?              // current progress info

    // Add files from drag-drop or file picker; scans off the main actor (isScanning meanwhile)
    func addFiles(urls: [URL]) async

    // Remove all items
    func clearAll()

    // Remove specific item
    func remove(item: ConversionItem)

    // Start batch conversion
    func startConversion() async

    // Cancel in-progress conversion
    func cancelConversion()

    // Convert one item whose output conflicted; the old output goes to the Trash
    func overwriteExistingOutput(of item: ConversionItem) async

    // Set or clear the backup folder (nil stops backing up)
    func updateBackupDirectory(_ url: URL?)
}

struct ConversionProgress: Sendable {
    let completed: Int
    let total: Int
    let currentFileName: String
    let currentPhase: ConversionPhase?      // .copying / .verifying
    let currentPhaseFraction: Double
    let processedBytes: Int64
    let totalBytes: Int64
    let fractionCompleted: Double           // copy and verification each count as one pass
    let bytesPerSecond: Double?             // over the last 5 s
    let estimatedSecondsRemaining: Double?
    let isBackingUp: Bool                   // the current pass is the backup copy
}
```

Output paths are unique within the list: a file whose output path collides (case-insensitively) with an earlier item's gets a `-2`, `-3`… suffix, and the row shows the output name.

Conversion runs on a background task via `Task { }`. Files are processed sequentially (no parallel copy — disk I/O bound). Each file:
1. Set status to `.converting`
2. For the output, then the backup (if set and the output succeeded): if the file already exists → fail unless `skipExisting`; a kept file must match the source size (and contents when verifying), otherwise fail as a conflict. Otherwise call `FileConverter.convert()` off the main actor, forwarding cancellation into it. Both copies are made from the original source, each verified on its own
3. Set status to `.completed` / `.verified` when either destination got a new copy, `.skipped` when both were kept, or `.failed` (a backup failure is prefixed "备份：")
4. Delete the original only after a verified conversion that was not cancelled, which with a backup means both copies passed
5. Append a manifest row in each destination that was attempted, and update progress

Cancellation: check `Task.isCancelled` between files; it is also forwarded into the running copy or verification.

Deleting originals requires verification: enabling `deleteOriginalAfterConversion` enables `verifyAfterConversion`, and disabling verification disables deletion. The UI asks for confirmation before starting a batch that deletes originals.

Progress is tracked in bytes: the copy callback and the verification loop write into a `TransferCounter`, which the controller samples four times a second to publish `progress`.

While converting, a `ProcessInfo` activity keeps the system awake, the window's close button is disabled, and ⌘Q asks for confirmation; confirming cancels the batch (removing the partial file) before quitting.

A failed item whose output conflicts (already exists, or differs from the source) offers "Overwrite". The new copy is verified first, then the old output is moved to the Trash, never deleted, since it may be another clip's only copy. Overwriting only replaces a destination whose file differs from the source; an identical one is kept, so a conflict in the backup never sends a good output to the Trash.

Storage preflight counts the bytes of ready items whose output doesn't exist yet, except files on the output's own cloning-capable volume: those become APFS clones and need no new space. The backup gets its own preflight (`backupPreflight`), and `backupSharesOutputVolume` flags a backup on the output's disk.

### Backup destination

An optional second folder, usually on another drive, receives its own verified copy of every file, at the same path below it as below the output (`ConversionItem.outputURL(in:)`, built from the item's layout and duplicate index rather than by comparing paths). Progress counts both copies. The backup gets its own `NEV2R3D_manifest.csv`. A backup folder that is the output folder itself is ignored. Choosing a backup folder queues every item again, so finished ones get backed up; outputs already in place are checked and kept. A remembered backup on a drive that isn't mounted stays selected and blocks starting (`isBackupMissing`), so a batch never silently runs without it; mount and unmount notifications refresh this.

Settings: the output directory, the backup directory, `skipExisting`, `verifyAfterConversion`, `outputLayout` and the card prompt are stored in `UserDefaults`; `deleteOriginalAfterConversion` always starts off. A remembered output directory that isn't mounted at launch stays in defaults but isn't shown.

Output layouts decide the folders below the output directory: `preserveStructure` mirrors the folders below what was added (single files land at the top), `flat` puts everything at the top, `byCard` uses the source volume's name, `byDate` a `yyyy-MM-dd` folder from the file's creation date. Changing the layout recomputes the outputs of items that haven't been converted.

The manifest (`NEV2R3D_manifest.csv` in the output directory) gets one row per processed file, ending with a `sha256` column when the file was verified. A manifest written before that column existed has its header upgraded in place.

`CardMonitor` watches `NSWorkspace` mount/unmount notifications (and checks already-mounted volumes at launch). A removable or ejectable volume with NEV clips under `DCIM` is offered as a card; it can be added in one click and ejected afterwards (not while converting or scanning).

Media previews may hard-link NEV files into `$TMPDIR/NEV2R3DPreview`; that folder is removed at launch and at quit so the links never keep a deleted original's space in use.

### Automatic updates

`UpdateController` fetches `https://apps.jiguang.fun/updates/nev2r3d/update.json` (`UpdateManifest`: version, build, minimum system, archive name, length, Ed25519 signature, notes) 5 s after launch and every 4 hours. A manifest whose `build` is higher than the running `CFBundleVersion` gets its zip downloaded into `~/Library/Caches/com.jiguang.NEV2R3D/Updates`. `UpdateInstaller.stage` accepts it only when the length and signature match the public key compiled into the app (`UpdateConfiguration.publicKey`) and the unpacked app has this bundle ID, exactly the manifest's build (higher than the running one) and a valid code signature. The staged app is swapped in with one `renamex_np(RENAME_SWAP)` next to the installed one, so the app is never missing or half-written:
- on quit (`applicationWillTerminate`), silently, unless the installed copy belongs to root (installed from the .pkg)
- from 重新启动以更新 in the banner or the alert after 检查更新…, which relaunches it; a root-owned copy is replaced through an administrator password prompt, after which it belongs to the user

Only a packaged `.app` checks for updates; one run from the disk image or translocated by Gatekeeper reports that it must be moved to Applications. Automatic checks fail silently; 检查更新… reports errors, "up to date", or offers to restart. The staging folder is cleared at every launch. `-UpdateFeedURL <url>` on the command line points a packaged app at another feed (HTTPS, or HTTP on localhost) for testing; updates still need the real signature.

## UI Specification

The UI follows Liquid Glass (macOS 26+). Glass belongs to the control layer that floats above content — the toolbar, the bottom action bar, buttons and badges. Content (the file table, the video) fills the window edge to edge and scrolls under the glass. Prefer system components: they adopt glass, dark mode, Reduce Transparency and Increase Contrast on their own. Don't draw custom material cards, borders or backgrounds.

### Window

- Title: "NEV2R3D", unified toolbar (`.windowToolbarStyle(.unified)`)
- Default size 980 × 680, minimum 760 × 520, freely resizable (`windowResizability(.contentMinSize)`)
- A single `Window` scene (no ⌘N second window). Close window → quit app (`applicationShouldTerminateAfterLastWindowClosed` returns `true`); the close button is disabled while converting and ⌘Q asks first
- File menu: 选择文件… (⌘O) and 选择文件夹… (⇧⌘O) replace "New"
- View menu: 转换 (⌘1) and 媒体 (⌘2) switch pages (`MainTabCommands`, through a focused scene value)
- App menu: 检查更新… after About (disabled while a check runs and in unpackaged builds)
- Files and folders opened from Finder ("Open With") or dropped on the Dock icon are added to the list (`application(_:open:)`, queued until the window exists)
- No Settings window, no menu bar extras

### Toolbar

- Principal: 转换 / 媒体 picker, `.pickerStyle(.tabs)` on macOS 27 and `.segmented` on macOS 26; items show title and icon
- Convert page, trailing: ＋ menu (选择文件… / 选择文件夹…), then a group with 只看失败 (enabled once something failed) and 清空
- Convert page subtitle: "5 个文件 · 253.8 MB · 1 个失败"
- Media page: leading 文件夹 / 刷新; trailing LUT toggle and LUT picker (its popover also opens 管理 LUT 库), then 加入转换 (`.glassProminent`). The media page removes the window title to make room.
- Every icon-only control has `.help` and an accessibility label

### Convert Page

```
┌──────────────────────────────────────────────────────────────────┐
│ ● ● ●  NEV2R3D              ( 转换 | 媒体 )          (＋)  (⚠ 🗑) │
│        5 个文件 · 253.8 MB                                        │
├──────────────────────────────────────────────────────────────────┤
│ 文件名          来源                 输出          状态       大小 │
│ ▤ DSC_0001.NEV  CardA/DCIM/100NIKON  DSC_0001.R3D  (等待中)  48 MB │
│ ▤ DSC_0002.NEV  100NIKON             DSC_0002.R3D  (已验证)  54 MB │
│ ▤ DSC_0003.NEV  100NIKON             DSC_0003.R3D  (失败) … [覆盖] │
│                     (the table scrolls under the bar)            │
│ ╭──────────────────────────────╮                (⚙) (开始转换) │
│ │ 💾 R3D_Output                 │                                │
│ │    需要 9.7 GB · 可用 379 GB  │                                │
│ │    ▓▓▓▓▓▓▓▓░░░░░░░░░░         │                                │
│ ╰──────────────────────────────╯                                │
└──────────────────────────────────────────────────────────────────┘
```

While converting, the destination capsule morphs into the progress readout and 开始转换 into 取消:

```
│ ╭─────────────────────────────────────────────────────────╮ (取消) │
│ │ DSC_0021.NEV · 复制中 51%   0/3 · 1.66 GB / 9.66 GB · 490 MB/秒 · 剩余约 40 秒 │
│ │ █████████░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░ │        │
│ ╰─────────────────────────────────────────────────────────╯        │
```

#### File Table (`FileListView`)

- SwiftUI `Table`, full width. Columns: 文件名 (film icon + name, sortable), 来源 (shortest folder path that tells same-named files apart), 输出 (primary color when renamed), 状态, 大小 (sortable, trailing)
- 状态 shows a tinted capsule badge: 等待中 (secondary), 已完成 / 已验证 (green), 已存在 (orange), 失败 (red, followed by the error text; full message in the tooltip). An inline `.glass` 覆盖 button follows output conflicts.
- The row being converted shows its own small progress bar and "复制中 51%" / "校验中 40%" instead of a badge
- Multiple selection. Delete removes selected pending rows. Context menu: 覆盖 (conflicts), 在 Finder 中显示, 拷贝 SHA-256 (verified rows, in `shasum` format), 移除 (pending). Double-click reveals in Finder. A verified badge's tooltip shows its SHA-256.

#### Empty State

- `ContentUnavailableView` with "拖拽 .NEV 文件或文件夹到此处", the app subtitle, and 选择文件… / 选择文件夹… as `.glass` buttons (a spinner while scanning)
- The whole window accepts drops (`acceptsFileDrops(into:)`, `.onDrop(of: [.fileURL])`); while dragging, an accent `ConcentricRectangle` outline follows the window corners

#### Bottom Bar (`ConversionBar`)

- A `GlassEffectContainer` in a bottom `safeAreaInset`; its elements morph with `glassEffectID`
- Destination: `.glass` capsule button with the folder's Finder icon (a drive's own icon on external volumes), the folder name, "需要 … · 可用 …" (red when there isn't enough space) and a capacity bar: space already used in grey, this batch in the accent color (red when it doesn't fit). The tooltip shows the full path; clicking chooses the directory.
- Backup: when a backup folder is set, a second, smaller `.glass` capsule follows the destination: the folder's icon, "备份：NAME", "需要 … · 可用 …" and a capacity bar. Orange "与输出同一磁盘" when it shares the output's disk; a red drive icon and "备份盘未连接" when it isn't mounted. Clicking chooses another folder.
- Options: circular `.glass` button opening a popover with switches for 跳过已存在的文件, 校验转换结果 (locked on while deleting originals) and 转换后删除原文件 (red, with a warning), plus the manifest location or error. A red dot marks a manifest error.
- Action: 开始转换 as `.glassProminent` (⌘↩); while converting, 取消 as `.glass` (Esc)
- The options popover starts with 输出结构 (a menu of the four layouts, with an example path for the first file), then 同时备份到 (选择… or the folder's name with a clear button, above a hint, the same-disk warning or "备份盘未连接"), then switches for 插入存储卡时提示, 跳过已存在的文件 and 校验转换结果
- While the backup copy runs, the readout and the row say "备份中 51%" / "校验备份 40%"

#### Batch Summary Banner

- After a batch, a glass capsule at the top: 转换完成 / 转换已取消 with "已转换 N · 已存在 N · 失败 N · size · 备份：NAME · 用时 …" (the backup part only when the batch had one) and the icon green, orange (failures) or grey (cancelled), followed by 在 Finder 中显示 (opens the output directory) and a dismiss button
- Cleared when a new batch starts, the list is cleared or the output directory changes

#### Card Banner

- In a top `safeAreaInset`: one glass capsule per detected card — "检测到存储卡「NAME」", "N 个 NEV · size" — followed by 加入转换 (`.glassProminent`, becomes "已加入"), 推出 (`.glass`, disabled while converting) and a circular dismiss button
- Eject errors appear below as a red glass capsule; tapping it clears it

#### Update Banner

- When an update is downloaded and verified, a glass capsule at the top: "NEV2R3D 1.3.0 已下载", "退出时自动安装 · 当前版本 1.2.1" (or "安装时需要管理员密码…"), the release notes as its tooltip, then 重新启动以更新 (`.glassProminent`, disabled while converting) and a dismiss button. Dismissing only hides it; the update still installs on quit

### Media Page

- `NavigationSplitView` with a floating glass sidebar listing clips (section header "folder · N 个视频"; proxies fold under their NEV behind a disclosure chevron)
- The sidebar section header offers 全部加入（N） for NEV clips not yet in the conversion list; rows show a small 已加入 (secondary) or 已转换 (green) capsule for clips already in it
- Each clip row has a 64 × 36 thumbnail with its duration (`VideoThumbnailProvider`, cached per file); a NEV uses its proxy's frame, and clips AVFoundation can't read show a film symbol
- Detail: `AVPlayerView` on black with `backgroundExtensionEffect()`, so the video continues, blurred, under the sidebar
- Over the player's top trailing corner: a previous / position / next capsule (`.glassEffect(.regular.interactive())`) and a glass status badge (preview source, LUT notices or errors). AVKit keeps the top leading corner for its own controls.
- Empty states use `ContentUnavailableView`; space, ↑ and ↓ work as shortcuts

### Interaction Flow

1. User drags files/folders anywhere on the window, uses ＋ / ⌘O / the empty-state buttons, opens them from Finder or the Dock, or adds an inserted card → files scanned in the background and added (deduplicated by source path)
2. User chooses the output directory in the bottom bar, and optionally a backup folder in the options popover (both remembered across launches)
3. User clicks 开始转换 (⌘↩), confirming first if originals will be deleted
4. Rows update in place; the bar shows progress, speed and time left
5. On completion: system notification if app not focused (`UNUserNotificationCenter`)
6. User can add more files and convert again

### Visual Style

- Liquid Glass only on the control layer, never on table rows or the video itself
- Standard components and glass button styles (`.glass`, `.glassProminent`) instead of custom backgrounds; no `.regularMaterial` cards or dashed borders
- Capsules for controls; `ConcentricRectangle` for anything that follows the window corners
- Accent color: system default; status colors green / orange / red as above
- Check every change in both light and dark mode

## Localization

Use the same `L10n` pattern as MacPolish. The `Localization.swift` file defines `LocalizationKey` enum and `L10n` helper.

Start with **en** and **zh-Hans** only. All user-visible strings must go through `L10n.string()`.

### Localization Keys

```
app.title = "NEV2R3D"
app.subtitle.en = "Convert NEV files to R3D for DaVinci Resolve RED workflow"
app.subtitle.zh = "将 NEV 文件转换为 R3D 格式用于达芬奇 RED 工作流"

dropZone.hint.en = "Drop .NEV files or folders here"
dropZone.hint.zh = "拖拽 .NEV 文件或文件夹到此处"
dropZone.selectFiles.en = "Select Files..."
dropZone.selectFiles.zh = "选择文件..."
dropZone.selectFolder.en = "Select Folder..."
dropZone.selectFolder.zh = "选择文件夹..."

fileList.count.en = "%d files added"
fileList.count.zh = "已添加 %d 个文件"
fileList.empty.en = "No files"
fileList.empty.zh = "暂无文件"
fileList.clear.en = "Clear"
fileList.clear.zh = "清空"

status.pending.en = "Pending"
status.converting.en = "Converting..."
status.completed.en = "→ R3D"
status.skipped.en = "Already exists"
status.skipped.zh = "已存在"
status.failed.en = "Failed"
status.failed.zh = "写入失败"

output.label.en = "Output:"
output.label.zh = "输出到:"
output.placeholder.en = "Select output directory"
output.placeholder.zh = "请选择输出目录"
output.select.en = "Select..."
output.select.zh = "选择..."
output.skipExisting.en = "Skip existing files"
output.skipExisting.zh = "跳过已存在的文件"

action.start.en = "Start Conversion"
action.start.zh = "开始转换"
action.cancel.en = "Cancel"
action.cancel.zh = "取消"

progress.format = "%d/%d"

notification.title.en = "Conversion Complete"
notification.title.zh = "转换完成"
notification.body.en = "%d files converted successfully"
notification.body.zh = "已成功转换 %d 个文件"
```

## Build & Packaging

Run `scripts/package_release.sh` to produce:
- `dist/NEV2R3D.app` — standalone universal (arm64 + x86_64) app bundle
- `dist/NEV2R3D.dmg` — the installer people download: a compressed disk image whose window shows the app, an arrow and an Applications link, plus `安装说明.rtf` (made by `scripts/make-dmg.sh`, see below)
- `dist/NEV2R3D.zip` — compressed archive
- `dist/NEV2R3D.pkg` — installer package

Version numbers come from git: `CFBundleShortVersionString` is the highest `vX.Y.Z` tag reachable from HEAD, and `CFBundleVersion` is `git rev-list --count HEAD`. With no such tag they fall back to `1.0.1` / `2`. The `APP_VERSION` and `APP_BUILD` environment variables override both. Tag a release (`git tag vX.Y.Z`) before packaging it.

The app icon comes from `Artwork/AppIcon.png`. It is a 1024 × 1024 RGBA image whose body follows the macOS icon grid: an 824 × 824 continuous-corner rounded rectangle, centred, with transparency around it. The script scales it into an `.iconset` and builds `AppIcon.icns` with `iconutil`.

The Info.plist declares `com.nikon.nev` (imported, extension `nev`) and `public.folder` as documents the app can open with `LSHandlerRank` `Alternate`, so it appears in Open With and accepts Dock drops without becoming anyone's default.

Bundle ID: `com.jiguang.NEV2R3D`

### Installer disk image

`scripts/make-dmg.sh <App.app> <output.dmg>` copies the signed app unchanged into a compressed disk image (`diskutil image create`, or `hdiutil` on hosts without `diskutil image`) with an `Applications` link, `安装说明.rtf` and the window layout from `packaging/dmg/`, then mounts the result read-only and checks the app's build and signature, the link, the guide and the layout. The guide (installing, the first-launch “仍要打开” step, updates, uninstalling; Chinese and English) is generated from `packaging/dmg/install-guide.html` with the app's version, build and minimum macOS, and links from `packaging/dmg/dmg.conf`. It needs no Finder, so it runs anywhere packaging does.

`packaging/dmg/layout.json` sets the window size, icon size and icon positions. `background.tiff` (1× and 2×) and `DS_Store` (the Finder layout file copied into every image) are generated from it; regenerate them only after changing the app name, the background or `layout.json`, then open a new disk image in Finder in Light and Dark Mode before committing:

```bash
scripts/dmg-layout.sh dist/NEV2R3D.app
```

Only Finder can create the reference to the background picture, so that step mounts a scratch image and has Finder set the picture (the first run asks for permission to control Finder); `scripts/dmg-ds-store.py` writes the rest from `layout.json`, so the window doesn't depend on the recording Mac's Finder settings.

### Publishing an update

```bash
git tag vX.Y.Z
scripts/package_release.sh
scripts/publish_update.sh [release-notes.txt]
```

`publish_update.sh` checks that `dist/NEV2R3D.zip` holds the packaged build, that a `vX.Y.Z` tag exists, that the keychain's signing key matches `UpdateConfiguration.publicKey`, and that the build is newer than the published one. It verifies the signature of the app in `dist/NEV2R3D.dmg` and compares it with the app in the zip. It signs the zip with `scripts/update_signing.swift`, uploads it as `NEV2R3D-<version>-<build>.zip` to `root@64.81.112.34:/var/www/updates/nev2r3d/` and checks the staged disk image’s SHA-256 before replacing `NEV2R3D.dmg`, then `update.json`. Finally, it checks the served build, zip contents, installer SHA-256 and Content-Length. nginx serves the feed and installer uncached and caches versioned zip files for one year.

Attach the installer, zip and pkg to the GitHub release. Keep the name `NEV2R3D-Installer.dmg` on GitHub so the product page links to the guided installer. The 1.3.1 release also has an older image under the name `NEV2R3D.dmg`.

```bash
cp dist/NEV2R3D.dmg dist/NEV2R3D-Installer.dmg
gh release upload vX.Y.Z dist/NEV2R3D-Installer.dmg dist/NEV2R3D.zip dist/NEV2R3D.pkg
```

The signing key exists only in this Mac's login keychain ("NEV2R3D update signing"). Back it up: without it no installed copy accepts another update, and a new key means reinstalling every copy by hand. Copies older than the first updater build (1.2.1 and earlier) have to be installed by hand once.

## Coding Conventions

- Match the style of the MacPolish project at `../MacPolish/`
- No comments unless the WHY is non-obvious
- No third-party dependencies
- All public API in `NEV2R3DKit` must use `public` access
- Internal Kit types that need cross-file visibility use `package`
- `Sendable` conformance on all models
- `@MainActor` on `ConversionController` and all views
- Controllers (`ConversionController`, `MediaBrowserController`, `LUTLibraryController`, `CardMonitor`, `UpdateController`) are `@Observable`: views own them with `@State`, receive them as plain `let`s, and use `@Bindable` only where they need `$` bindings. Models they store are `Equatable`, so assigning an unchanged value doesn't update views
- A setting persisted in `didSet` must not have a default value when `init` assigns it: Observation runs `didSet` on that second assignment and would write the default to UserDefaults
- Disk state Observation can't see (`isBackupMissing`) reads `mountRevision`, which mount and unmount notifications bump through `volumesDidChange()`
- Icon-only buttons still get a text label (`Button(title, systemImage:action:)` or a `Label` with `.labelStyle(.iconOnly)`), never a bare `Image`
- Use `Bundle.module` for resources
- Format file sizes with `ByteCountFormatter` (`.file` style)
- Use `NSOpenPanel` for file/folder selection (not `.fileImporter` — more control)
- Drag and drop via `.onDrop(of:)` with `UTType.fileURL`
- Sequential file processing (no parallel I/O)
- Handle `Task.isCancelled` between files for clean cancellation
- Error handling: catch at controller level, set `ConversionItem.status = .failed` with message
