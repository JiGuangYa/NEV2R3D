# NEV2R3D

macOS utility that converts Nikon .NEV files to .R3D format for DaVinci Resolve RED workflow.

**This is NOT a format transcoding app.** The operation is: copy file to output directory with `.R3D` extension. DaVinci Resolve reads Nikon Z6III NEV data through its RED pipeline when the extension is `.R3D`.

## Tech Stack

- **Language**: Swift 6.0 (strict concurrency)
- **UI**: SwiftUI, macOS 14+ (Sonoma)
- **Build**: Swift Package Manager (no Xcode project)
- **Dependencies**: None — pure Apple frameworks only
- **Distribution**: Ad-hoc signed .app bundle via `scripts/package_release.sh`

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
- **Controller** → `ConversionController` (ObservableObject) owns state and orchestrates conversions
- **Views** → SwiftUI views in `Views/`, driven by `ConversionController`

### File Structure

```
NEV2R3D/
├── CLAUDE.md
├── Package.swift
├── Localization/
│   └── supported_localizations.txt
├── scripts/
│   ├── generate_app_icon.swift
│   └── package_release.sh
└── Sources/
    ├── NEV2R3D/
    │   └── NEV2R3DApp.swift
    └── NEV2R3DKit/
        ├── Resources/
        │   ├── en.lproj/Localizable.strings
        │   └── zh-Hans.lproj/Localizable.strings
        ├── Models/
        │   └── ConversionItem.swift
        ├── Services/
        │   ├── FileScanner.swift
        │   └── FileConverter.swift
        ├── Views/
        │   ├── MainView.swift
        │   ├── DropZoneView.swift
        │   └── FileListView.swift
        ├── ConversionController.swift
        └── Localization.swift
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
    /// Given a list of URLs (files or directories), return all .NEV file URLs.
    /// Directories are scanned recursively.
    /// Match case-insensitively: .nev, .NEV, .Nev all qualify.
    /// Never accept .NEF — that is Nikon's still-photo RAW, not video.
    static func scan(urls: [URL]) -> [URL]
}
```

### FileConverter

Performs the actual file copy + rename.

```swift
enum FileConverter {
    /// Copy sourceURL to outputDirectory, changing extension to .R3D.
    /// Returns the output URL on success.
    /// Throws if:
    ///   - source file doesn't exist
    ///   - output directory doesn't exist or isn't writable
    ///   - copy fails (disk full, permissions, etc.)
    /// Does NOT overwrite — caller checks existence first.
    static func convert(source: URL, outputDirectory: URL) throws -> URL
}
```

Implementation: `copyfile(3)` with `COPYFILE_CLONE` (instant APFS clone on the same volume, regular copy otherwise) — the file content is identical, only the extension changes. The copy goes to a hidden `.<name>.R3D.nev2r3d-partial` file next to the output, which is fsynced, verified, then renamed, so an interrupted or failed copy never leaves a file under the final `.R3D` name. The copy callback checks `Task.isCancelled`, so cancelling stops a copy mid-file. Verification compares sizes and, unless the copy was a clone, the full contents byte for byte.

### ConversionController

```swift
@MainActor
final class ConversionController: ObservableObject {
    @Published var items: [ConversionItem] = []
    @Published var outputDirectory: URL?          // user-selected output dir
    @Published var skipExisting: Bool = true       // skip if .R3D already exists
    @Published var isConverting: Bool = false
    @Published var progress: ConversionProgress?   // current progress info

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
}
```

Output paths are unique within the list: a file whose output path collides (case-insensitively) with an earlier item's gets a `-2`, `-3`… suffix, and the row shows the output name.

Conversion runs on a background task via `Task { }`. Files are processed sequentially (no parallel copy — disk I/O bound). Each file:
1. Check if output already exists → mark failed unless `skipExisting`; a skipped output must match the source size (and contents when verifying), otherwise mark failed as a conflict
2. Set status to `.converting`
3. Call `FileConverter.convert()` off the main actor, forwarding cancellation into it
4. Set status to `.completed` / `.verified` or `.failed`; delete the original only after a verified conversion that was not cancelled
5. Update progress

Cancellation: check `Task.isCancelled` between files; it is also forwarded into the running copy or verification.

Deleting originals requires verification: enabling `deleteOriginalAfterConversion` enables `verifyAfterConversion`, and disabling verification disables deletion. The UI asks for confirmation before starting a batch that deletes originals.

Progress is tracked in bytes: the copy callback and the verification loop write into a `TransferCounter`, which the controller samples four times a second to publish `progress`.

While converting, a `ProcessInfo` activity keeps the system awake, the window's close button is disabled, and ⌘Q asks for confirmation; confirming cancels the batch (removing the partial file) before quitting.

A failed item whose output conflicts (already exists, or differs from the source) offers "Overwrite". The new copy is verified first, then the old output is moved to the Trash, never deleted, since it may be another clip's only copy.

Settings: the output directory, `skipExisting` and `verifyAfterConversion` are stored in `UserDefaults`; `deleteOriginalAfterConversion` always starts off. A remembered output directory that isn't mounted at launch stays in defaults but isn't shown.

## UI Specification

### Window

- Title: "NEV2R3D"
- Default size: 520 × 620
- Minimum size: 440 × 480
- Resizable vertically (file list grows), horizontally constrained
- `windowResizability(.contentSize)`
- Close window → quit app (`applicationShouldTerminateAfterLastWindowClosed` returns `true`)
- No Settings window, no menu bar extras

### Layout (top to bottom)

```
┌──────────────────────────────────────────────────┐
│                                                  │
│  NEV2R3D                                         │
│  将 NEV 文件转换为 R3D 格式用于达芬奇 RED 工作流   │
│                                                  │
│  ┌ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ┐   │
│  │         folder.badge.plus (SF Symbol)     │   │
│  │                                           │   │
│  │   拖拽 .NEV 文件或文件夹到此处              │   │
│  │                                           │   │
│  │    [选择文件...]      [选择文件夹...]       │   │
│  └ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ┘   │
│                                                  │
│  已添加 3 个文件                        [清空]    │
│  ┌──────────────────────────────────────────┐    │
│  │  ○  DSC_0001.NEV                48.2 MB  │    │
│  │  ✓  DSC_0002.NEV → R3D         52.1 MB  │    │
│  │  ⊘  DSC_0003.NEV  (已存在)      44.8 MB  │    │
│  │  ✕  DSC_0004.NEV  (写入失败)    38.5 MB  │    │
│  └──────────────────────────────────────────┘    │
│                                                  │
│  输出到: ~/Desktop/R3D_Output       [选择...]     │
│  ☑ 跳过已存在的文件                               │
│                                                  │
│  ████████████░░░░░░░░░  5/12 · 240.5 MB         │
│                                                  │
│                                    [开始转换]     │
└──────────────────────────────────────────────────┘
```

### Component Details

#### 1. Header

```swift
VStack(alignment: .leading, spacing: 8) {
    Text("NEV2R3D").font(.largeTitle.weight(.semibold))
    Text(subtitle).font(.title3).foregroundStyle(.secondary)
}
```

#### 2. Drop Zone (`DropZoneView`)

- Rounded rectangle with dashed border (`StrokeStyle(dash: [8, 4])`)
- Background: `.regularMaterial`
- Center: SF Symbol `folder.badge.plus` (size 36) + instruction text
- Below: two `.bordered` buttons — "Select Files" and "Select Folder"
- **Drag hover state**: border color changes to `.accentColor`, background opacity increases
- Accepts: files (`.fileURL`), filtered to `.NEV` extension + directories
- On drop: call `controller.addFiles(urls:)`
- "Select Files" opens `NSOpenPanel` with `allowedContentTypes: [.init(filenameExtension: "nev")!]`, `allowsMultipleSelection: true`
- "Select Folder" opens `NSOpenPanel` with `canChooseDirectories: true`, `canChooseFiles: false`

#### 3. File List (`FileListView`)

- Header row: "已添加 N 个文件" (left) + "清空" button (right, `.plain` style, only visible when items > 0)
- Scrollable `List` with `.inset(alternatesRowBackgrounds: true)` style
- Each row shows:
  - Status icon (see below)
  - Filename (`.body` font, truncated middle)
  - Status text for non-pending items (`.caption`, `.secondary`)
  - File size right-aligned (`.caption.monospacedDigit`, `.secondary`)
- Status icons (SF Symbols):
  - `.pending` → `circle` (gray)
  - `.converting` → `progress.indicator` (spinning, accent color) — use `ProgressView().controlSize(.small)`
  - `.completed` → `checkmark.circle.fill` (green)
  - `.skipped` → `minus.circle.fill` (orange)
  - `.failed` → `xmark.circle.fill` (red)
- Right-click/swipe on pending item → remove from list
- Empty state: show "暂无文件" centered in list area
- The list should take up all available vertical space (flexible frame)

#### 4. Output Directory Selector

- `HStack`: label "输出到:" + truncated path + "选择..." button
- Path display: `.caption.monospaced`, truncated head (show `...nt/R3D_Output`)
- Default: nil (must select before converting)
- If nil, show placeholder "请选择输出目录" in `.secondary` color
- Below: Toggle "跳过已存在的文件" (bound to `controller.skipExisting`)

#### 5. Progress Bar

- Only visible during conversion (`controller.isConverting == true`)
- `ProgressView(value:total:)` with linear style
- Right side text: "5/12 · 240.5 MB" (completed count / total count · total size processed)
- Animate appearance with `.transition(.opacity)`

#### 6. Action Button

- Primary action button, bottom-right aligned
- States:
  - No items or no output dir → "开始转换" disabled
  - Ready → "开始转换" enabled, `.borderedProminent`
  - Converting → "取消" destructive style
  - Done → "开始转换" (re-enabled for another batch)
- `controlSize(.large)`

### Interaction Flow

1. User drags files/folders or uses picker → files scanned, added to list (deduplicated by source path)
2. User selects output directory
3. User clicks "开始转换"
4. Files convert sequentially, status updates in real-time
5. On completion: system notification if app not focused (`UNUserNotificationCenter`)
6. User can add more files and convert again

### Visual Style

Follow the existing MacPolish style:
- `.regularMaterial` backgrounds on cards
- `RoundedRectangle(cornerRadius: 12, style: .continuous)` for containers
- 20px padding on main content
- 16px spacing between sections
- Accent color: system default (blue)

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
- `dist/NEV2R3D.dmg` — compressed read-only disk image with /Applications symlink, made with `diskutil image create from` (`hdiutil create` on hosts without `diskutil image`)
- `dist/NEV2R3D.zip` — compressed archive
- `dist/NEV2R3D.pkg` — installer package

Version numbers come from git: `CFBundleShortVersionString` is the highest `vX.Y.Z` tag reachable from HEAD, and `CFBundleVersion` is `git rev-list --count HEAD`. With no such tag they fall back to `1.0.1` / `2`. The `APP_VERSION` and `APP_BUILD` environment variables override both. Tag a release (`git tag vX.Y.Z`) before packaging it.

Bundle ID: `com.jiguang.NEV2R3D`

## Coding Conventions

- Match the style of the MacPolish project at `../MacPolish/`
- No comments unless the WHY is non-obvious
- No third-party dependencies
- All public API in `NEV2R3DKit` must use `public` access
- Internal Kit types that need cross-file visibility use `package`
- `Sendable` conformance on all models
- `@MainActor` on `ConversionController` and all views
- Use `Bundle.module` for resources
- Format file sizes with `ByteCountFormatter` (`.file` style)
- Use `NSOpenPanel` for file/folder selection (not `.fileImporter` — more control)
- Drag and drop via `.onDrop(of:)` with `UTType.fileURL`
- Sequential file processing (no parallel I/O)
- Handle `Task.isCancelled` between files for clean cancellation
- Error handling: catch at controller level, set `ConversionItem.status = .failed` with message
