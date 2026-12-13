# DocHelper

DocHelper (formerly PDF Helper) is a Flutter app for reading and working on
documents on phones and desktops, with engines written from scratch in Rust. It
reads, merges, splits, organizes, scans, protects, extracts text from and
recognizes text in PDFs, locally. It is growing into a full document app:
Word, Excel, PowerPoint, WPS and LibreOffice files, text files and more, each
with its own engine library. [PLAN.md](PLAN.md) is the plan and the progress
record for that work.

**Android** remains the store release target. [Desktop builds](#desktop-builds)
are available from source for Linux, Windows and macOS. The Linux x64
bundle passed launch, conversion, save, reopen and draft recovery checks.
Mac and Windows still need native testing.

On Android, ads and release crash reporting use
network services. Ask AI is enabled. Document processing runs locally,
and model downloads and optional web search use the network. The assistant
asks for confirmation before saving edits to an existing document. iOS is deferred.

Start with the [documentation index](docs/README.md):

- [Application baseline](docs/APP_BASELINE_2026-10-06.md): current features, architecture, storage and configuration.
- [Production audit](docs/PRODUCTION_AUDIT_2026-10-07.md): verification evidence, defects fixed for release and outstanding release checks.
- [Renderer capabilities](docs/RENDERER_CAPABILITIES_2026-10-06.md): supported PDF features and concrete compatibility limits.
- [Improvements](IMPROVEMENTS.md): work beyond the current baseline.
- [Plan](PLAN.md): the DocHelper roadmap, with one engine library per kind of file.

## Start a document or open an older file

On **Files**, use **Open file** to pick a document even if the phone has
no filter for that extension. In **Formats**, search for an extension or
a program name to see what can be edited and what needs a new copy.
**Templates** starts a letter, meeting notes, monthly budget, invoice,
project proposal or progress update. The spreadsheets calculate totals.
Each presentation has four slides and speaker notes.

| Files | What to expect |
| --- | --- |
| Word for DOS 5.0, Word 6/95, Windows Write (WRI), AbiWord (ABW), early OpenOffice Writer (SXW), unprotected EPUB and FictionBook (FB2) | Import body text and save a DOCX copy. Layout and pictures are omitted. Fast-saved Word 6/95 and some code pages are unsupported. EPUB requires readable XHTML in the book's reading order. |
| WordPerfect (WP, WP5, WP6, WPD) and Microsoft Works for Windows (WPS) | Import body text from WordPerfect 5, 6 and some Mac files, or Works documents with an MN0 or TEXT stream. Save a DOCX copy. Special characters and page layout may change. WPS Writer files still use the Word importer. |
| Hangul (HWP 5 and HWPX) | Import the main paragraphs into a DOCX copy. Tables can be flattened or omitted. Older HWP and protected files are unsupported. PDF output needs system fonts for the document's language. |
| Apple Pages (PAGES) | Import the body of supported XML and IWA packages into a DOCX copy. Text boxes, pictures, templates and page layout may be missing. Look for a saved preview in the original package. |
| Excel 2–4 worksheets and Excel 5/95 workbooks (XLS) | Save an XLSX copy with supported local formulas, number formats, the workbook date system and row and column sizes. Other formulas keep stored results, which can be stale. Charts, linked data and some styling are omitted. |
| Excel Binary Workbook (XLSB) | Save an XLSX copy with supported local formulas, number formats and row and column sizes. Other formulas use their last stored results and will not update. Charts and macros are omitted. |
| PowerPoint 97–2003 (PPT) | Convert to PPTX with slide visibility and supported transitions. Check the layout. Legacy shape animations and sounds are omitted. |
| OpenOffice Calc (SXC) | Save an XLSX copy with supported local formulas, dates, durations and percentages. Other formulas keep their cached results where available. Links, charts and some styles are omitted. |
| Lotus 1-2-3 (WKS and WK1), dBASE (DBF), SYLK (SLK and SYLK) and DIF | Import stored cell values and save an XLSX copy. Cached results can be stale. Dates may be serial numbers. Formula definitions, formatting, charts and database memo files are omitted. |
| Draw (ODG, OTG, FODG) and early OpenOffice Impress and Draw (SXI, STI, SXD, STD) | Open drawings and slides in Slides and save a new ODP. Some styles, embedded objects and effects can change. |
| Visio drawings and templates (VSDX, VSDM, VSTX, VSTM) | Import basic geometry, labels and single-shape masters as slides. The ODP copy may omit symbols, connectors, layers and custom styles. Visio macros are excluded. |
| XPS and OpenXPS (XPS, OXPS) | Import Unicode text, simple paths and some embedded PNG and JPEG images in reading order. The ODP copy uses a single page size. Check custom fonts, clipping and pictures before relying on the result. |
| Apple Numbers (NUMBERS) | Open stored values in Sheets and save an XLSX copy with one worksheet per table. Saved formula results may be stale. Dates and elapsed times use standard number formats. Text columns expand to fit short labels, which can change print pagination. Out-of-range values appear as days. Charts, original styling, formulas and some cell types are omitted. |
| Apple Keynote (KEY) | Use **Open file** to import slide text, simple table values and supported embedded PNG and JPEG pictures. Early Keynote 1 files can supply titles and bullets. Save an editable ODP copy. Check layout and cropping before sharing. Notes, master objects and animations are omitted. Private keys also end in `.key`, so the storage scan skips this extension. |

In Documents, Sheets and Slides, **More → Import details** shows import
warnings and offers to save a copy. For iWork, HWPX, packaged drawings and
fixed pages, **Browse original package** lists the source files and any
saved preview. It is also available if import fails. Some previews show
only a cover or the first page.

### Formulas, charts and slide shows

Enter `=LET(rows,FILTER(A2:B20,B2:B20>0),SORT(rows,2,-1))` in an
empty part of a sheet to list positive amounts in descending order. Edit
the first cell to change a result that fills several cells. If a cell
blocks the output, the formula shows `#SPILL!` and leaves the existing
value alone. A result can fill up to 100,000 cells within the workbook
budget. Excel may open saved results as fixed array ranges.

For example, put `=MAP(SEQUENCE(3),LAMBDA(x,x*x))` in A1. The results
are 1, 4 and 9. In B1, enter `=SUM(A1#)` to total the range. Changing
the 3 to a 4 in A1 updates the total from 14 to 30. You can also use
inline `LAMBDA` with `REDUCE`, `SCAN`, `BYROW`, `BYCOL` and `MAKEARRAY`.

In an Excel workbook, choose **More → Named functions → New function**.
Name it `ProductTo`, enter `=LAMBDA(x,IF(x<=1,1,x*ProductTo(x-1)))` and
choose **Apply**. Enter `=ProductTo(4)` in a cell to get 24, or use
`=MAP(SEQUENCE(4),ProductTo)` to get 1, 2, 6 and 24. Functions are available
throughout the workbook unless you switch on **Only on** for the active
sheet. Select an existing function to edit it. Excessive recursion returns
`#NUM!`. Deeply nested calculations may reach the expression limit sooner.

In an Excel workbook, open a chart tab or choose **View charts** on the
sheet toolbar. **Show chart values** displays the data in a table. Simple
local ranges reflect edits. Other sources use saved values when available.
PowerPoint uses saved values. Previews cover column, bar, area, line,
scatter, pie and doughnut charts. They show at most 12 series and 512
points per series. Supported combinations of columns, lines and areas
can use two value scales. Series on the right axis are marked **(R)**.
Stacked combinations, custom styling and 3D effects can be missing.

Choose **Edit chart** in the chart gallery or select a PowerPoint chart
on a slide and choose **Edit chart**. Preview a new title, series name
or colour, choose **Apply**, then save. Linked and complex titles and
series names stay protected. You can change series colours on line, bar,
column and area plots with simple fills. Chart types and source ranges
stay unchanged.

In **Present**, tap, swipe, or use the arrow keys to move through builds
and slides. Escape ends the show. PPTX supports appear, fade, wipe and
fly entrances and exits on whole shapes and explicit paragraph ranges.
Bullets appear with their text and hidden paragraphs retain their space.
The show follows simple straight and curved motion paths. Slide
transitions include fade, push, cover and wipe. Reduced motion keeps
the steps and skips the movement.
Directions and timing can differ. Character effects, media and
interactive triggers are outside this playback subset. Slide PDF
exports are static and include supported chart previews.

For imported documents, **Save** creates a separate file even before the
first edit. Keep the original to preserve anything the importer cannot read.
Encrypted files and application-specific variants may need the original app.

## Features

| Area | Available now |
| --- | --- |
| Files | PDF, Word, Excel, PowerPoint and text files on the device; All/Recent/Starred/Created and kind filters, filename/folder search, sorting, list/grid, covers, share, rename and linked-copy deletion; "New text file" and import |
| Text files | Open, edit and save `.txt`, `.md`, `.json`, logs and other text, keeping the original encoding, byte-order mark and line endings; find and replace, undo/redo, encoding and line-ending choices, JSON formatting; large files open read-only by line |
| Viewer | Continuous scrolling, pinch/double-tap zoom, document-wide scrolling while zoomed, sharper rerendering, page jump, find in document, text selection/copy and tool shortcuts |
| Assemble | Ordered merge and output batches; split by range, selection or individual pages |
| Edit | Page rotation/reordering/deletion, metadata, AES-256 protection and password removal |
| Extract | Content-stream text extraction for copying or saving as text; OCR for pages with no text layer |
| Recognize text | On-device OCR of printed Latin-script text, from the viewer's top bar or Tools; keeps the text in the app or saves a searchable copy with an invisible text layer |
| Scan | Camera/gallery input, perspective crop/straighten, six filters, undo/redo, multipage image-to-PDF and searchable scans (OCR, on by default) |
| Output | Named PDFs, collision handling, preview, explicit Save and optional Auto Save |
| Settings | Dark/light theme, output quality/location, searchable scans, notifications and applicable ad privacy choices |

Four tabs—Files, Tools, Scan and Settings—provide the main navigation. Tools
reuse a selected working document. Android offers one **Open with** entry for
PDFs and text files; external launches go directly to the right screen. Word,
Excel and PowerPoint files open in their respective editors. Adding a sheet
to a CSV or TSV offers to create an XLSX copy and preserves the original.

Files search matches names and folders, not PDF contents; the viewer's find
searches the open document's text. Last-read restoration, interactive form
editing and redaction remain future work. Image-only PDFs have no selectable
or searchable text until it is recognized. The viewer shows a **Recognize
text (OCR)** button for pages without text and, once the text is read, asks
whether to keep it in the app (selection and find use it whenever that file
is opened here; the PDF is unchanged) or save a searchable copy. Text from
password-protected PDFs is kept only until they are closed. OCR reads printed
Latin-script text only, not handwriting or other scripts. Password protection does not expose printing/copying/editing restrictions.
The app supports different merge-input passwords through temporary decryption.

## PDF engine

[`flutter_pdf_core`](https://github.com/koundinyalanka1/flutter_pdf_core) is a
Git submodule under `packages/`. Its Rust parser, object model, document
operations, text extraction and page renderer are exposed through `dart:ffi`.
Standalone image codecs are dependencies of that engine; there is no second PDF
parser or viewer fallback.

The renderer includes paths/dashes, text painting and clipping, common embedded
font outlines, inline/XObject images, JPEG 2000/JBIG2, shadings and patterns,
blend modes, Form transparency groups, masks, default layer visibility and
annotation/widget appearances with common fallbacks.

Compatibility is bounded. Vertical writing, arbitrary composite-font CMaps,
Type3 glyph programs, advanced colour management/overprint, page transparency
groups and some annotation details remain limited. Warnings report many
unsupported or approximate cases, but warning coverage is incomplete:
**no warning does not establish exact rendering**. Displayed signature artwork
does not verify a signature, and rewriting signed PDFs invalidates signatures.
See the renderer document before making compatibility claims.

## Desktop builds

Open a file with **Open file**, use a recent or starred path, or start a new
document, spreadsheet, presentation or text file. Templates, the searchable
format guide, PDF tools, theme and backups are in the sidebar. The sidebar
moves into the menu on smaller windows. DocHelper lists files you choose
without scanning your home directory. The [format table](#start-a-document-or-open-an-older-file)
also applies to desktop. Mobile scanning and on-device AI are outside this
desktop workspace.

| Where | Windows and Linux | macOS | Action |
| --- | --- | --- | --- |
| Workspace | Ctrl+O | ⌘O | Open a file |
| Workspace | Ctrl+N | ⌘N | Browse templates |
| Recent or Starred | Ctrl+F | ⌘F | Focus search |
| Editors | Ctrl+S | ⌘S | Save |
| Office editors | Ctrl+Shift+S | ⌘Shift+S | Choose a copy format |
| Editors | Ctrl+W | ⌘W | Go back through the editor's save prompt |

Existing writable documents use the engine's verified save and backup.
Choose a new name for imports, explicit copies and new files. A cancelled
save leaves the editor open. Future recovery drafts follow the saved file.
If an edit is interrupted after a draft was written, reopen that file and
choose **Restore**. The saved version stays intact until you save again.
Opening an older version in **Backups** asks where to put an editable copy
and leaves the backup intact.

A split PDF result has **Save all** for one destination folder.
Use **Save as** to keep a single PDF tool result.
Working PDF output can be removed when clearing the application cache.

### Build and check on each host

Use a recursive checkout, Flutter with Dart 3.12.1 or newer (below 4.0),
Rust 1.92+, Python 3.9+ and the desktop toolchain for the host. Check
`flutter doctor -v` first. The desktop targets do not use the Android NDK.

| Host | Requirements | Release directory |
| --- | --- | --- |
| Linux | Clang, CMake, Ninja, pkg-config, GTK 3 development libraries, OpenGL ES 2 runtime | `build/linux/x64/release/bundle` |
| Windows | Visual Studio Desktop development with C++, Windows SDK and the matching MSVC Rust target | `build/windows/x64/runner/Release` |
| macOS 14+ | Xcode, CocoaPods, command line tools and rustup with both Apple Mac targets | `build/macos/Build/Products/Release/DocHelper.app` |

From the app root, run the following. On Windows use `py -3` for `python3`.

```sh
git submodule update --init --recursive
python3 scripts/build_desktop.py --test --package-dir build/desktop
```

The script runs Flutter and checks every Dart binding against the six packaged
native libraries before archiving. With `--test`, Flutter loads those same
libraries and checks sheet and slide editing, chart and paragraph playback,
draft recovery, backups, PDF tools and OCR.
The tests use a simulated file chooser. Check the native Open and Save
dialogs separately on each host. The script prints the archive's SHA-256.
Use `--check-only PATH --test` with a trusted local release directory to
repeat the checks without rebuilding. Keep each bundle intact when moving it.

To exercise the app on the host desktop, unset any `*_CORE_LIB_PATH`
overrides. Replace `linux` below with `macos` or `windows` as appropriate.

```sh
flutter test -d linux integration_test/editor_workflows_test.dart
flutter test -d linux integration_test/office_compatibility_test.dart
flutter test -d linux integration_test/pdf_workflows_test.dart
flutter test -d linux integration_test/ocr_test.dart
```

CMake builds the Rust libraries on Linux and Windows. On macOS the script
first runs `bash scripts/build_libs.sh macos --with-pdf`. This builds
universal dylibs for Apple Silicon and Intel and refreshes the tracked PDF
binary in its submodule. Xcode embeds and signs the libraries. The script
verifies the local signature. Distribution signing and notarization are
separate release steps. The macOS 14 minimum comes from the bundled
`flutter_edge_ai_litertlm` plugin.

On Linux run `./DocHelper/pdfhelper "/path/to/file.numbers"` after extracting
the archive. On Windows run `DocHelper\pdfhelper.exe "C:\Files\report.docx"`.
Both accept local paths and file URLs. On a Mac use Finder's **Open With**
or `open -a DocHelper "/path/to/file.pages"` after installing the app.
Use single-file iWork packages. Directory-based packages are unsupported.
If macOS grants access only to the selected file, approve the containing
folder when prompted so the engine can verify its temporary copy. A recent
file can need reselecting after a restart.

## Development setup

Use Flutter with Dart **3.12.1 or later, below 4.0**: the engine dependency sets
this effective minimum. Native builds need Rust 1.92 or later; Android needs its SDK,
NDK, `cargo-ndk` and the Rust Android targets. macOS host tests need a macOS
native library and Apple build tools.

```bash
git clone --recurse-submodules <repository-url>
cd pdfhelper
flutter pub get
cargo install cargo-ndk
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
bash scripts/build_libs.sh android --with-pdf   # every engine, PDF included, on all cores
bash scripts/build_libs.sh macos --with-pdf     # on a Mac (Windows: .\scripts\build_libs.ps1 android -WithPdf)
flutter run
```

For an existing clone, initialize the engine with
`git submodule update --init --recursive`. The build script locates an installed
NDK or accepts `ANDROID_NDK_HOME`. Run `macos` only on a Mac when its host
library is needed. Explicit targets avoid the script's macOS default also
attempting the deferred iOS build.

Rebuild native libraries after engine changes, then rebuild the Flutter app;
hot reload cannot replace native binaries. The per-format engines' binaries
are not committed; the Android build refuses to start when one is missing or
older than its Rust source. Missing native libraries fail the
Android build preflight. Runtime availability checks also give the app a
readable error if its engine cannot load.

### From a clean tree to an installed app

`scripts/clean.sh` and `scripts/clean.ps1` remove everything generated or
downloaded (Flutter build output, Rust `target/`, engine binaries, the Gradle
wrapper, Pods and `test_corpus/`), never a git-tracked file. After a clean,
rebuild the libraries and install the app as follows. Connect a phone with USB
debugging on, or start an emulator, first.

Windows (PowerShell, from the repository root):

```powershell
.\scripts\clean.ps1 -DryRun                # optional: see what would go
.\scripts\clean.ps1                        # -KeepCorpus keeps test_corpus/
git submodule update --init --recursive
flutter pub get
.\scripts\build_libs.ps1 android           # text, sheet, word, slide, archive; add -WithPdf to rebuild PDF too
flutter devices                            # note the device id
flutter run -d <device-id>                 # debug build, installed and started
```

macOS / Linux (bash, from the repository root):

```bash
bash scripts/clean.sh --dry-run            # optional: see what would go
bash scripts/clean.sh                      # --keep-corpus keeps test_corpus/
git submodule update --init --recursive
flutter pub get
bash scripts/build_libs.sh android         # add --with-pdf to rebuild PDF too
flutter devices
flutter run -d <device-id>
```

- To install without attaching a debugger, build the APK and install it:
  `flutter build apk --debug`, then
  `adb install -r build/app/outputs/flutter-apk/app-debug.apk`. The debug
  app (`com.yourmateapps.pdfhelper.debug`) installs next to a Play copy.
- The first build after a clean downloads Gradle and the Android
  dependencies again, so it takes several minutes.
- `build_libs.ps1` needs `cargo-ndk` and an NDK; it adds missing Rust
  Android targets itself and falls back to the GNU Rust toolchain when the
  Visual C++ linker is unavailable. If PowerShell blocks the scripts, run
  `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once.
- For host tests after a clean, also build the host libraries:
  `.\scripts\build_libs.ps1 host` (sets `*_CORE_LIB_PATH` in the session),
  or `bash scripts/build_libs.sh host` then
  `eval "$(bash scripts/build_libs.sh env)"`.

## Source layout

| Path | Responsibility |
| --- | --- |
| `lib/screens`, `lib/widgets` | App routes, document workflows, viewer and controls |
| `lib/services/pdf_core_service.dart` | Engine availability and path-based native operations |
| `lib/services/pdf_service.dart`, `pdf_raster.dart` | Operation workflows, raster scheduling and bounded caches |
| `lib/services/pdf_library_service.dart`, `public_pdf_save_service.dart` | Discovery, linked document records and public-copy lifecycle |
| `lib/services/scan_image_store.dart` | Owned scan temporary files and cleanup |
| `lib/providers`, `lib/models` | Preferences, themes and UI/document models |
| `lib/ai`, `lib/config/features.dart` | On-device assistant, document tools and feature gate |
| `android/app/src/main/kotlin` | Incoming PDF URI handling, storage access and public exports |
| `packages/flutter_pdf_core/rust/crates` | `pdf_core`, `pdf_ops`, `pdf_text`, `pdf_render`, `pdf_ai`, `pdf_ffi` |
| `packages/doc_common` | Shared Rust crates for every engine: `doc_zip`, `doc_xml`, `doc_encoding`, `doc_ffi` |
| `packages/flutter_text_core` | The text-file engine (Rust `text_core`/`text_ffi`, Dart `TextCore`) |
| `packages/flutter_sheet_core` | The spreadsheet engine, in progress (Rust `sheet_core`) |
| `lib/models/doc_kind.dart`, `lib/services/document_router.dart` | Kinds of file, and which screen opens each |
| `lib/services/document_save_service.dart` | Saving edited documents in place or as public copies |

## Storage, privacy and advertising

The Files tab scans readable storage in the background. Broad discovery access
is optional; without it, app documents and individual imports still work.
Android storage protections continue to apply. The first scan after a new grant
shows progress; routine refreshes reuse cached results while discovery runs.

Android Save retains a private working PDF and publishes a durable copy under
`Download/PDFHelper` or `Documents/PDFHelper`. Public copies survive uninstall.
Linked rename/delete operations cover tracked working and public copies, with
partial failures reported. Scan sessions clean files they own and preserve
borrowed originals when an edit is cancelled.

A consent-aware bottom banner appears on the home screen and viewer. Reading
does not trigger interstitials. An available interstitial may appear after every
fourth successful document-producing operation in a session. Debug/profile use
test ad units; Android release uses configured production units. UMP gates ad
requests, and Settings exposes privacy choices when required.

Firebase Crashlytics initializes only in release mode. Firebase Analytics is
not a dependency. The app disables backup/cleartext traffic and does not require
broad photo/video or microphone permissions. See the
[privacy policy](https://yourmateapps.github.io/pdfhelper/privacy-policy.html)
and current audit for configuration and release-account checks.

## Validation and release

Use a clean checkout with the pinned submodules. Set `ANDROID_NDK_HOME` to
the installed NDK directory and `ANDROID_DEVICE_ID` to an ID shown by
`flutter devices`. Build the host libraries and rerun the affected
tests before building the Android bundle. Include the PDF engine for a
release, even though development builds can use its checked-in libraries.

```bash
bash scripts/build_libs.sh host --with-pdf
bash scripts/build_libs.sh test --with-pdf --jobs 1
flutter analyze --no-fatal-infos
eval "$(bash scripts/build_libs.sh env)"   # *_CORE_LIB_PATH for every engine
flutter test test/ai/document_safety_test.dart test/ai/doc_tools_and_ai_test.dart
bash scripts/build_libs.sh android --with-pdf
flutter test integration_test -d "$ANDROID_DEVICE_ID"
flutter build appbundle --release
python3 scripts/check_android_native.py build/app/outputs/bundle/release/app-release.aab \
  --manifest build/native-engines.json
```

Keep the manifest with the build. It records the checkout revisions, whether local
sources changed, lockfile and binding digests, tool versions, packaged engine
hashes and bundle hash. The check compares Dart symbol names to each of the
18 packaged libraries. Run the editor and PDF workflows on a 16 KB device
to check actual calls. Also try publishing to Downloads and Documents, then
retry a failed public update and verify the edit appears exactly once.

The Office integration tests create their own files in the app cache.
They check Excel 4 conversion, the 1904 date system, named functions,
chart values after undo and redo, and PowerPoint effects after editing
and exporting a chart. They also verify that the original XLS is unchanged.

To check actual MediaStore writes on a dedicated Android 10+ test device,
run the following from the project root after building the Android engines.
This installs the debug app and a separate instrumentation APK. The tests
create and remove temporary files in Downloads and Documents.

```sh
flutter build apk --debug
(cd android && ./gradlew :app:assembleDebugAndroidTest)
adb -s "$ANDROID_DEVICE_ID" install -r -t build/app/outputs/flutter-apk/app-debug.apk
adb -s "$ANDROID_DEVICE_ID" install -r -t build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk
python3 scripts/check_android_storage.py "$ANDROID_DEVICE_ID"
```

The script reports the API, architecture and page size. It checks every
test result and the final count because adb can exit successfully even
when a test fails. Add `--require-16k` on the 16 KB test device to reject
a run on a 4 KB system before instrumentation starts. Use a dedicated test
device because instrumentation stops the debug app and discards unsaved work.

Check three-button navigation in portrait and landscape when Android uses
the light theme and DocHelper uses the dark theme, then reverse the themes.
With large text enabled, edit a chart title and rotate the screen while
the keyboard is open. Also enter a multiline formula, save, close and
reopen the workbook. Confirm both the formula and its result.

Release builds require `android/key.properties`, or an external signing file
selected through `ORG_GRADLE_PROJECT_signingPropertiesFile`. Missing signing
credentials fail the release build; there is no debug-key fallback. Debug uses
the separate `com.yourmateapps.pdfhelper.debug` application ID. Keep signing
credentials outside version control.

Local builds skip Crashlytics mapping uploads. The intended production pipeline
opts in with `ORG_GRADLE_PROJECT_uploadCrashlytics=true`. For an APK, also run
Android Build Tools `zipalign -c -P 16 4 <apk-path>`. Static native alignment
checks do not replace runtime testing on a genuine 16 KiB-page Android system.

Record engine changes in the submodule and its matching revision in this
repository, including corresponding native artifacts or reproducible builds.
The production audit records the current snapshot, evidence and remaining
phone/account/store work. Passing automated checks alone does not imply Play
approval or a published release.
