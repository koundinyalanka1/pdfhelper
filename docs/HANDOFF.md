# Hand-off: where DocHelper stands and how to carry on

## Current status, 13 December 2026

Start with [AGENTS.md](../AGENTS.md), [PLAN.md](../PLAN.md) and the
[release steps](../README.md#validation-and-release). The October notes
below are historical. Their working tree and release status have changed.

- Android 15 x86-64 ran the nine integration workflows, including a HEIC
  conversion and OCR on a synthetic three-page scan. The test APK used
  the same native libraries as the app. After fixing the public storage
  code, the rebuilt debug APK passed all 12 MediaStore tests. The Android
  package passed signature, ZIP and 16 KB alignment checks. The emulator
  used 4 KB pages, a 480 by 854 display at 213 dpi and software emulation.
  Without KVM the first instance repeatedly lost system services before
  installation. A CPU-based virtual clock and more time for Android system
  startup made the run possible. Android reported a launch wake-lock
  timeout during a cold start. Do not infer device speed or real phone
  stability from the results. Repeat on physical ARM64 and 16 KB devices.
- Android opened a copy of Apache POI's testEXCEL_4.xls from a MediaStore
  URI and saved a new XLSX in Download/DocHelper. The original stayed
  unchanged and the published XLSX matched the working file byte for byte.
  All 980 cells and 157 formulas matched the Linux conversion. Only the
  timestamps in docProps/core.xml differed. Rotating the display and
  opening the public XLSX through Android after a force stop preserved
  the copy and showed the sheet again.
- With Android in light mode and DocHelper in dark mode the three
  navigation buttons were hard to see. The app now uses Android's
  brightness for the navigation buttons and their background. The
  status bar follows the document editor. The cold-launch test changes
  both themes independently and moves the bar to the side. On Android
  15 the navigation color is explicitly transparent so the system can
  provide contrast behind the buttons when using edge-to-edge layouts.
  Sampling the Home icon against the dominant navigation bar colour
  gave a contrast ratio of 7.7 to 1 on the final APK in both orientations.
  The original after-save screenshot measured 1.5 to 1.
- On Android 15 the first MediaStore run passed nine tests and failed
  invalidSourceAndNamesAreRejected. An empty PDF was accepted. Public
  saves and updates now check the PDF name or MIME type before writing,
  compare the byte count with the initial source length and sync the
  output before publishing. Empty text files remain valid. See the
  README for the Android instrumentation commands. The new Python checker
  rejected the original failed run despite a successful adb exit. It also
  rejected this 4 KB emulator with --require-16k enabled.
- The complete app suite ran against the six libraries from the extracted
  Linux release. It passed 1,116 tests and skipped four checks. The two
  missing-archive-engine cases passed separately with that engine absent.
  PDF validation ran separately with the 149-file corpus and passed 47
  tests. Only the optional AI model check remains unverified. The Python
  checks passed 13 tests. Flutter analysis reported 118 informational
  deprecation notices and no warnings or errors.
- Simulating a 320 dp phone at double text size exposed two problems.
  Rotating with the chart editor open overflowed the sheet underneath.
  When entering long formulas, Enter could move off the screen. The
  controls now scroll when necessary and the formula field limits its
  height. Tests also check that swiping the grid still moves the cells.
- The Linux x64 release passed 75 bundle tests and matched the archive
  after extraction. In a separate X11 session the packaged app opened
  a copy of Apache POI's testEXCEL_4.xls. Saving through the native
  dialog produced an XLSX with 980 cells and 157 formulas. The app
  reopened the copy and the source stayed byte-for-byte identical.
  In a two-slide PPTX, advancing, reversing and replaying the chart builds
  restored the same frames. Right advanced to slide two and Escape
  returned to the editor. After the theme changes, the workbook and all
  six slideshow frames matched the earlier run pixel for pixel at the same
  resolutions. These runs used software graphics.
- The eight Linux integration checks include three new workflows in
  integration_test/office_compatibility_test.dart. The Excel tests convert
  a 1904-system sheet, save the XLSX again and reopen it. They test a named
  LAMBDA, a MAP spill, a linked chart and undo/redo in a second workbook.
  The PowerPoint test checks the saved title, colour, series name and
  timing. It exports a two-page PDF and renders the first page.
- The Excel and PowerPoint changes require the matching sheet and slide
  submodules and the shared doc_opc chart code. Rebuild the native
  libraries together. The older Linux and Android runs below describe
  earlier revisions.
- Optimized Linux runs passed 211 shared Rust tests, 122 sheet tests and
  52 slide tests. Two manual fixture writers were ignored. The two
  Flutter plugins passed 11 tests. The app passed 109 tests covering
  the editors, library, chart edits, slide shows, iWork, page imports,
  four XLS files and seven XLSB files. The four XLS conversions retained
  all 270 formulas and matched the original values across 1,255 cells
  after recalculation. Both plugins analyzed cleanly. App analysis
  reported 118 informational notices. The shared suite passed with
  RUST_TEST_THREADS=1 after the Android builds finished. During builds
  the XML timing test exceeded its limit and a mutation test lost its
  /proc memory reading as the worker exited. Both limits are unchanged.
- The earlier Linux x64 release passed 72 tests covering desktop, backup, OCR,
  PDF and Office editing. Some also run in the app suite. Its archive
  matched the built bundle on extraction. All 137 bindings resolved.
  The extracted libraries passed a repeat run of 25 Office tests.
  The Android debug APK passed signature and ZIP alignment checks. All
  137 symbols were present on each of three ABIs. The 33 ELF64 libraries
  passed the 16 KB checks. The code and read-only data sections in all
  18 packaged engine libraries matched the local builds. Device playback
  and native macOS and Windows validation remain open.
- Run test/compatibility/chart_show_test.dart and both editor screen tests
  with the rebuilt libraries. Set DOCHELPER_XLSB_SAMPLES to the directory
  containing the calamine XLSB fixtures for binary_sheet_test.dart.
  For the original Excel cases set DOCHELPER_XLS_SAMPLES to the Apache
  POI test-data/spreadsheet directory with testEXCEL_3.xls, testEXCEL_4.xls,
  testEXCEL_5.xls and testEXCEL_95.xls. The test checks the displayed
  values after a full recalculation as well as the formula counts.
  DOCHELPER_IWORK_SAMPLES and DOCHELPER_PAGE_SAMPLES enable the other
  local import suites. Sample documents stay outside version control.
- XLSB, Excel 2–4 worksheets and Excel 5/95 workbooks retain supported
  local formulas. XLSX conversion preserves the 1904 date system. The
  earlier BIFF cases cover single worksheets. Excel 4 workbook containers
  and legacy charts remain outside this import path. SXC keeps basic
  expressions, repeated relative references, dates, durations and
  percentages. Unsupported formulas keep stored results when available.
  Save converts these files to a separate XLSX. The editor shows the
  source format until conversion succeeds.
- Use More → Named functions in Excel workbooks. Workbook and sheet names
  can define scalar LAMBDA functions, including calls from array helpers.
  Sheet scope wins. Each evaluation permits up to 16 nested names and
  8,192 name evaluations. Array and expression limits still apply.
  Exceeding the name limits gives #NUM!. Verify resizing in desktop Excel
  since it can treat saved array formulas as fixed ranges.
- Excel and PowerPoint support title, series name and colour edits on
  eligible charts. Linked series names are protected. Verify the right
  axis in mixed plots. Simple sheet ranges refresh from cells. Other
  previews rely on cached data. In Present, check explicit paragraph
  ranges with their bullets, reverse steps, reduced motion and paths.
  Character effects, interactive triggers and legacy PPT shape animations
  remain unsupported. The desktop release script now includes the sheet,
  slide and chart tests on each host when run with `--test`.
- [Desktop build instructions](../README.md#desktop-builds) cover Linux,
  Windows and macOS. Use Python 3.9+ on each host. Run
  `python3 scripts/build_desktop.py --test --package-dir build/desktop` to build,
  verify bindings, run Flutter tests using all six libraries, and archive
  the release. A failure stops packaging.
  For a manual launch unset any `*_CORE_LIB_PATH` overrides from host tests.
  Linux x64 was built with Flutter in release mode. A private X11 display
  showed the desktop workspace, a Numbers workbook, a two-slide Keynote
  presentation and native Open and Save panels. All 137 required symbols
  were present. Saving testMultipleSheets.numbers through the native
  dialog produced an XLSX with nine worksheets. It reopened in the
  release app and the Numbers SHA-256 remained unchanged. A second native
  test moved a text file, saved to another name, made an edit, interrupted
  the app and restored the edit. The saved bytes stayed unchanged until
  Ctrl+S. Desktop backups use application support storage. After verifying
  the archive and all 32 files, the extracted app opened a two-slide Keynote
  file from a path with spaces, accented Latin and Japanese characters.
- With all six packaged engine paths and `DOCHELPER_TEST_BUNDLE=1`, the
  Flutter app run passed 1,086 tests including the 75 compatibility cases.
  Four tests skipped, including the optional AI bundle and the external
  PDF corpus. Both missing-library
  tests passed separately with `ARCHIVE_CORE_LIB_PATH` set to a nonexistent
  file. The six Flutter engine suites passed 76 tests. Five Linux integration
  tests covered the editors, PDF workflows and OCR. The six Rust workspaces
  and shared crates passed 1,133 tests across their latest release-mode runs.
  Two ignored helpers write fixtures. The HEIC gallery check
  needs Android. Flutter analysis reported 115 info notices.
- The separate PDF validation run passed 40 tests with 140 files, including
  58 font and 28 layout samples. Nine downloads returned HTTP 429 or 404.
  These gaps cover Hebrew, Thai and Vietnamese examples, the Mahabharata,
  the 143 MB directory and four historical scans. The corpus completeness
  check and cases requiring the missing files remain open. The sample planner
  now preserves different PDFs with the same basename. On Linux the test
  helper checks the final worker memory peak as well as live samples.
  Run `python3 -B -m unittest discover -s scripts` for the helper tests.
- Rebuilt the five non-PDF Android engines with NDK 28.2.13676358. The
  staged native libraries, including the checked-in PDF libraries, passed
  the 137-symbol check on arm64-v8a, armeabi-v7a and x86_64. All 12 64-bit
  libraries passed the 16 KB alignment check. Repeat the check on the
  actual release AAB and test the app on a device before publishing.
- On macOS 14+ run RunnerTests in the Runner scheme after building the
  universal libraries. Test Intel and Apple Silicon, including Finder
  **Open With** at startup and while an unsaved editor is active. Check
  choosing and declining the parent folder for an atomic save. Ensure
  Cancel keeps the draft and the original. Verify the signature and
  notarize before distribution. On Windows, check launching from Explorer,
  Unicode paths, a read-only file and saving by keyboard. Neither native
  build has been tested on this Linux machine.
- In the desktop workspace try **Ctrl+O**, **Ctrl+N** and **Ctrl+F**.
  Use Command on a Mac. In each editor try save, closing with unsaved
  edits and reopening the result. The desktop test in
  `test/screens/desktop_home_test.dart` uses native engines with a test
  file panel. A Numbers save should ask for an XLSX destination once,
  then keep editing that copy. Make another edit, allow time for a draft,
  interrupt the app, then reopen the XLSX and check **Restore**. The saved
  bytes must stay unchanged until the next save. Try cancelling a backup
  restore and saving an edited copy. Verify the original backup is intact.
  The desktop workspace never scans Documents.
- The Files tab has Open file, Templates and Formats. The six templates use
  the editors' in-memory documents. See the [format table](../README.md#start-a-document-or-open-an-older-file)
  for text imports, stored-value imports and package previews. Use Open file
  for Keynote. The storage scan deliberately ignores the shared `.key` suffix.
- After changing `packages/doc_common/crates/doc_iwork/`, rebuild the
  Word, Sheet and Slide host libraries and run `bash scripts/build_libs.sh android`.
  Gradle checks every non-PDF engine against the newest shared sources.
  The Bash build stages all three ABIs before copying them so cached
  engines also pass this check. The shared crate handles bounded XML
  and IWA input, table tiles and slide order. Open a Numbers workbook with
  multiple tables and try **More → Import details → Save XLSX copy**.
  Check **Save ODP copy** with Keynote. Compare the originals and copies
  on a device. Speaker notes and master text must stay out of the copy.
  Check dates and durations in the grid, formula bar and saved XLSX.
  The last worksheet of testMultipleSheets.numbers has 2009-01-02 in B1
  and 219 hours in C1. On the Transactions worksheet, E1 should show
  “Beginning Balance” in full after conversion. LibreOffice printed this
  sample on ten pages after widening the columns, up from nine. Check
  Keynote 1 title and bullet positioning and check local PNG and JPEG
  pictures in the saved ODP. Next gaps include picture
  crops and rotations, inherited font styles, charts and preview-only files.
- Rebuild the Word plugin after changes in `word_core/src/legacy/`. The
  importers for WordPerfect, Microsoft Works, Hangul and Pages read the
  main text into a new DOCX. Word for DOS 5.0 uses the Write reader.
  Try **More → Import details** and **Save DOCX copy** before editing.
  Check **Browse original package** on Pages and HWPX if the body is missing.
  Verify Korean text in the editor and exported PDF with Android fonts.
- For public sample tests, build host Word, Sheet, Slide and PDF libraries and
  load the environment from `scripts/build_libs.sh env`. Install system
  fonts covering Korean. From the app root run

  ```bash
  python3 scripts/download_compatibility_corpus.py
  export DOCHELPER_WORD_SAMPLES="$PWD/build/compatibility/word"
  export DOCHELPER_PAGE_SAMPLES="$PWD/build/compatibility/pages"
  export DOCHELPER_IWORK_SAMPLES="$PWD/build/compatibility/iwork"
  flutter test test/compatibility
  ```

  The iWork checks include 13 Numbers workbooks and seven Keynote decks
  that convert and reopen. Eight fixtures exercise the unsupported paths,
  including protected, empty and master-only documents. The tests check
  worksheet names, cell types, values, dates, elapsed times, slide text,
  order, PDF export and original bytes. The Rust tests use constructed
  pictures and image references to cover XML and IWA packages. Some older
  APXL files contain hidden example text in unreferenced placeholders.
  Do not copy it to the presentation.

  The first Word run converted 21 samples from LibreOffice, Apache Tika
  and hwpxlib. Five had no readable body, one was protected and six used
  unsupported versions or formats. The suite checks those 12 refusals
  separately. It checks for known text before and after conversion, and
  for unchanged original bytes. These checks do not compare visual layout.
- Rebuild Slide for the host and Android after changes in
  `slide_core/src/portable/`. Draw and early OpenOffice packages reuse
  the ODP reader. Visio and XPS build new ODP pages. Check **Import details**,
  saving before any edits, and **Browse original package** on a phone.
  The [format table](../README.md#start-a-document-or-open-an-older-file)
  describes the supported subsets.
- With the host libraries loaded, point `DOCHELPER_PAGE_SAMPLES` at a folder
  of readable examples and run `flutter test test/compatibility/page_import_test.dart`.
  The check creates copies and PDFs in a temporary folder. The first run
  used six LibreOffice Draw and Impress files, five Apache POI and libvisio
  diagrams, Microsoft's sample1.xps, and the Artifex tiger and colorcirc
  drawings. Keep samples outside Git. Compare rendered pages as well as
  text and counts. The colorcirc labels use private-use characters and
  can appear as boxes. Grouped Visio stencils, XPS font mapping and clipping need work.
- Rebuild Word and Sheet for the host and Android. Their new import paths
  are in `word_core/src/bookshelf.rs` and `sheet_core/src/vintage.rs` plus
  `vintage/packaged.rs`. Test the Files flow in
  `test/screens/library_workspace_test.dart`, the three editor suites and
  `test/screens/archive_screen_test.dart`. The large-document test also
  exercises the faster plain DOCX paragraph path for counts and replacement.
- Twelve public files were opened, converted and reopened through the Linux
  Flutter plugins. Apache POI supplied Word6, Word6_sections, Word6_sections2
  and Word95. Calamine supplied biff5_write and seven binary Excel workbooks
  including short_cell_records and sheet_names_order. Original bytes, imported
  text, stored worksheet values and sheet order were checked. These samples
  do not cover every variant. Still test Android provider permissions, large
  text, landscape mode and public saves on a device.
- The assistant is enabled. A change to an existing file requires a preview
  and a current source revision. A failed public copy can be retried separately.
  Use a full path for ambiguous names and a sheet index for workbook edits.
- Adding or duplicating a sheet in a delimited file now offers an XLSX copy.
  A lossy CSV or TSV save is refused. For unrepresentable text, the assistant
  offers a UTF-8 copy. The Backups screen lists old backups alongside new
  ones that distinguish identically named files by source.
- Use the pinned engines together with the shared crates. Rebuild the host
  libraries and all five non-PDF Android libraries after the shared changes.
  PDF changes here affect test fixtures and the test runner only.
- Linux verification covered the shared and engine Rust suites, Flutter
  plugin tests, targeted app tests, and the editor workflow with host libraries.
  The debug APK passed symbol, ZIP and 16 KB ELF checks. The local host lacked
  Carlito. Install fonts-crosextra-carlito to exercise its font-specific checks.
- Device work remains. Run both integration suites on a 16 KB Android system,
  verify failed publication and retry on real storage, and try the model on a
  real document. Rebuild all six engines before signing a release.

## October 2026 hand-off

Written 2026-10-18 at the end of the session that finished phase 10's
first wave; brought up to date on 2026-10-19 by the Windows session that
finished waves 2 and 3 in the working tree (see "Uncommitted work in this
checkout"). It is for whoever continues: another coding agent or a person.
Read it with the app's [AGENTS.md](../AGENTS.md) (the rules) and
[PLAN.md](../PLAN.md) (the plan and the full progress log).

## In one paragraph

DocHelper is a Flutter app, Android first, that opens, edits and saves
PDF, Word, Excel, PowerPoint, OpenDocument, WPS, text, Markdown, HTML,
JSON, picture and archive files, with every engine written from scratch in
Rust. Phases 0 to 9 of [PLAN.md](../PLAN.md) are done: every file kind the
plan names opens, and the editable ones save back in place. Phase 10
(hardening and release) is nearly done. Wave 1 is committed. Waves 2 and 3
(hardening each editor engine, mutation fuzzers, draft autosave, editor
accessibility, a Backups screen) and the release configuration
(Crashlytics NDK, low-memory exit reports, a privacy-policy draft) are
done and checked in the working tree, **not committed** (the owner asked
for no commits). Still to do: the checks this Windows machine could not
run (listed below), the device rounds that need the owner's Mac or a
phone, the owner's release steps, and the release itself.

## What the MVP does

The everyday jobs of PLAN §1, as the code stands (none has been tried on a
phone or emulator since phase 2; see "Not checked yet" below):

- **PDF.** Fast viewer (multi-threaded, region rendering, pixel-identical
  to before), search, text selection, fill forms, sign, annotate, stamp
  page numbers and watermarks, merge, split, compress, password
  protection, pages to pictures, scan to PDF. Saves are incremental
  updates. A page too complex to draw in full is shown as far as it got,
  with a "page too complex" notice; one that fails or passes the 30 s
  timeout shows a placeholder with Retry instead of an endless spinner.
- **Word** (DOCX, ODT edited in place; RTF, Word 97-2003 `.doc` and WPS
  `.wps` imported and saved as DOCX; the engine can import TXT and
  Markdown too, but the app opens those in the text editor). Reflowing reading
  view, one paragraph edited at a time, find and replace, styles, lists,
  tables, pictures, page view and PDF export.
- **Spreadsheets** (XLSX, ODS edited in place; CSV; XLS and WPS `.et`
  imported). A custom-painted grid, about 240 functions, recalculation,
  number formats, row and column edits, PDF export.
- **Presentations** (PPTX, ODP edited in place; PPT and WPS `.dps`
  imported). Slides drawn as scenes, text edits, slide reorder, add and
  delete, a slide show, PDF export.
- **Text.** Any text file, saved back in its own encoding, byte-order mark
  and line endings; Markdown and HTML shown as a page; JSON as a tree.
- **Other files.** Pictures (zoom, turn, share, make a PDF), ZIP, TAR and
  gzip archives (browse, open, share, extract all), making a ZIP, flat
  OpenDocument (`.fodt/.fods/.fodp`), and "open with another app" for the
  rest.
- **Around them.** The Files tab finds the phone's PDFs, office
  documents, `.txt`/`.md` files and ZIPs (not pictures, HTML, JSON or
  TAR/gzip, which open through "Open with" or Tools > Open a file);
  "Open with" from other apps; saving in place, or a public copy in
  `Download/DocHelper` or `Documents/DocHelper`; New blank documents;
  engine errors reported to Crashlytics by kind (never with file names).

## Repositories

Work happens on `main` everywhere (the owner's rule; a cloud session's
harness may name some other branch, but the owner's rule wins). The
engines are git submodules of the app: commit and push inside one first,
then commit its gitlink in the app.

| Path | Repository | `main` at hand-off |
| --- | --- | --- |
| `.` (the app) | `koundinyalanka1/pdfhelper` | the latest commit that changes this file (`git log -1 -- docs/HANDOFF.md`) |
| `packages/flutter_pdf_core` | `koundinyalanka1/flutter_pdf_core` | `6d63d1c` |
| `packages/flutter_text_core` | `koundinyalanka1/flutter_text_core` | `b28a205` |
| `packages/flutter_sheet_core` | `koundinyalanka1/flutter_sheet_core` | `e748c82` |
| `packages/flutter_word_core` | `koundinyalanka1/flutter_word_core` (private) | `7d3520d` |
| `packages/flutter_slide_core` | `koundinyalanka1/flutter_slide_core` | `b99b5a1` |
| `packages/flutter_archive_core` | `koundinyalanka1/flutter_archive_core` | `8e52cbe` |
| `packages/doc_common` | none yet: part of the app's tree | (app) |

**Branches.** The owner wants `main` and nothing else in every
repository. On 2026-10-18 four other branches were left, all fully merged
into `main` (0 commits of their own). This session's GitHub access was
refused (HTTP 403) when it tried to delete them, so they still need
deleting, on GitHub's Branches page or with `git push origin --delete
<branch>` from a machine with full access:

- `pdfhelper`: `ccr-7000243f-cl0s82`, `production-audit-fixes`
- `flutter_pdf_core`: `production-audit-fixes`
- `flutter_sheet_core`: `ccr-7000243f-cl0s82`

`doc_common` gets its own repository once the owner creates
`koundinyalanka1/doc_common`; its [AGENTS.md](../packages/doc_common/AGENTS.md)
says how to move it.

Every repository has an `AGENTS.md` (the guide for any coding agent) and a
`CLAUDE.md` that imports it. The engines' guides were written on
2026-10-17, just before wave 1 landed: where they describe B1-B4 work
(`save_verified`, the 16 MB-stack backstop, PDF render budgets) as
coming, it has landed. Where a guide says to save with
`write_file_atomically`, phase 10 moves user files to `save_verified`.

### Changed since the engine guides were written

Wave 2 work on 2026-10-18 and 19 (PLAN.md's progress log has the detail)
changed things the engines' `AGENTS.md` files still describe the old way.
Trust this list, and the code, over them:

- **Saving.** Text, sheet, Word and slide saves go through
  `doc_ffi::save_verified` (written beside the file, read back, checked,
  then renamed). Each engine exports `<kind>_set_backup_dir`, and the app
  (`lib/services/engine_backups.dart`) points all four at a private
  `Backups` folder at start-up and sweeps stale temporary files from its
  own folders (`text_remove_stale_temp_files`).
- **File limits.** Decks open up to 200 MB (was 512 MB). On 32-bit
  builds, text, Word and workbook files open up to 128 MB (256 MB on
  64-bit), and workbooks hold at most 4 million cells (20 million on
  64-bit).
- **Counts read from files are clamped:** list starts (0 or 1 to 32,767),
  letter and Roman labels, ODT and DOCX column spans (1,024; 4,096
  columns a row), RTF cells (63 a row), PowerPoint group nesting (64) and
  ODP list nesting (10), non-finite slide lengths, and JSON indentation
  (64 levels, at most eight times the input).
- **Formulas.** Arrays past 4 million values, `&` past 32,767 characters,
  and loop-sized functions (FACTDOUBLE, COMBIN, COMBINA, PERMUT, DDB,
  CUMIPMT, CUMPRINC) past their limits answer `#NUM!` or `#VALUE!`.
- **Pictures.** Word, WPS and PowerPoint 97-2003 imports decode pictures
  under one `doc_art` budget each; the slide screen draws pictures past
  50 megapixels as grey boxes.
- **Robustness.** A slide edit that panics restores the deck; Extract all
  remembers the next free number per name; the four editor screens report
  every caught failure (kind and size only).
- **Sheets (uncommitted).** An in-tree `FastHasher` (`fasthash.rs`) for
  the calculation maps; the cell budget set from the phone's memory
  (`sheet_set_cell_budget`, 2 to 4 million cells, from
  `EngineBackups.setMemoryBudgets`); undo budgeted by bytes
  (`UNDO_BUDGET`, 4 MB) with structural edits recorded as inverses;
  `_xlfn._xlws.`, `SINGLE` and `ANCHORARRAY` kept when formulas are
  written back; every edit, undo, redo and recalculation off the UI
  isolate (`_applyAsync`, with a busy overlay), and a panicking edit
  restores the workbook.
- **Word (uncommitted).** `tree::find_path` and `paragraphs` are
  iterative; find, replace-all, counts, outline and plain text run off
  the UI isolate with a busy state; table rows load in windows
  (`loadRows`); pictures decode at display size (`cacheWidth`).
- **Text (uncommitted).** `doc_encoding::encode_lossless` pads text typed
  after a cut-off UTF-16 or UTF-32 character to a whole code unit.
- **Drafts (uncommitted).** `DraftService` and `EditorDraft` save a draft
  of the text, Word, sheet and slide editors a few seconds after an edit
  and when the app is hidden; reopening offers to restore it; Save or
  Discard deletes it. PDF fill-and-sign has no drafts yet.
- **Backups screen (uncommitted).** Settings > Backups
  (`lib/screens/backups_screen.dart`) lists the private `Backups` folder,
  newest first. Opening one works on a copy in the app's documents
  (`name (backup).ext`), so the backup itself is never changed; it can
  also be shared. Backups are kept by file name only (`doc_ffi`'s
  `back_up`), so the screen cannot put one back over its original.

## Setting up a fresh machine

Follow "Setting up" in [AGENTS.md](../AGENTS.md). What this session's Linux
cloud machine needed on top of it (4 CPUs, about 9 GB of free disk):

- Flutter 3.47.7 at `/opt/flutter`, installed during the session (the
  machine's image did not have it): `git clone --depth 1 -b 3.47.7
  https://github.com/flutter/flutter.git /opt/flutter`, then
  `/opt/flutter/bin/flutter --version` fetches the rest. Rust 1.97 came
  with the image (1.92 or newer is needed: the PDF engine's vendored
  codecs ask for it).
  `export PATH=/opt/flutter/bin:$HOME/.cargo/bin:$PATH`.
- `git submodule update --init --recursive` (the Word engine's repository
  is private: the session needs access to it). Submodules come up on a
  detached HEAD: run `git submodule foreach git switch main` (each `main`
  equals its gitlink at hand-off) before editing or committing in one.
- Some Rust tests pass without checking anything when the system lacks
  what they use: Carlito and Liberation fonts in
  `/usr/share/fonts/truetype` (`fonts-crosextra-carlito`,
  `fonts-liberation`), `pdftotext` and `pdfinfo` (`poppler-utils`) and
  `prlimit`. All were present here; install them on a new machine.
- For Android binaries and an APK: `rustup target add
  aarch64-linux-android armv7-linux-androideabi x86_64-linux-android`,
  `cargo install cargo-ndk`, the NDK r27c zip, the command-line tools and
  `sdkmanager --licenses`, and `android/local.properties` with
  `flutter.sdk=` and `sdk.dir=` (git-ignored).
- Maven Central answers 429 to shared cloud addresses. This Gradle init
  script, saved as `~/.gradle/init.d/central-mirror.gradle`, fixes it:

  ```groovy
  def mirror = 'https://maven-central.storage-download.googleapis.com/maven2/'
  def redirect = { repo ->
      if (repo instanceof MavenArtifactRepository && repo.url.toString().startsWith('https://repo.maven.apache.org')) {
          repo.url = mirror
      }
  }
  settingsEvaluated { settings ->
      settings.pluginManagement.repositories.all(redirect)
      settings.dependencyResolutionManagement.repositories.all(redirect)
  }
  allprojects {
      buildscript.repositories.all(redirect)
      repositories.all(redirect)
  }
  ```
- LibreOffice (`soffice`) was installed and is handy for making test files
  and for checking that saved files open (`soffice --headless
  --convert-to`).
- The corpus (`test_corpus/`, git-ignored, about 220 MB) comes from the
  `scripts/download_*_corpus.py` scripts. Wikimedia throttles cloud
  addresses for hours; the files it refuses make the PDF sweep's only
  failures.
- Disk fills fast: Gradle caches, `build/` and the engines'
  `rust/target/debug` folders can all be deleted when it does.

## Checking the state

The owner's preference: after a change, run the changed engine's tests and
the screen tests that use it, not the full app suite (it takes long and
spends the usage budget). Run the full suite only when the owner asks.

From the app root, after the setup:

```bash
bash scripts/build_libs.sh host
bash scripts/build_libs.sh test
eval "$(bash scripts/build_libs.sh env)"
flutter analyze
flutter test
(cd packages/doc_common && cargo test --release)
(cd packages/flutter_pdf_core/rust && cargo test --workspace --release)
```

Results at hand-off (2026-10-19, this machine, after the wave 2 work):

| Check | Result |
| --- | --- |
| `cargo test --release` in `doc_common` | 176 passed |
| PDF engine, `cargo test --workspace --release` | 572 passed |
| `build_libs.sh test` (debug: shared crates 176, then text 94, sheet 80, word 26, slide 29, archive 26) | 431 passed |
| `flutter analyze` | 25 issues (also 25 before phase 10) |
| `flutter test` (the app, every engine loaded) | 798 passed, 2 skipped, 8 failed |

The app's 8 failures are all in `test/pvs_pdf_test.dart`, the PDF corpus
sweep, for corpus files Wikimedia would not serve: the 143 MB city
directory (4 tests), the Iliad and Ramayana (3) and one language sample
(1). Without the `eval` line the engine tests skip themselves and the
suite "passes" having tested less.

### Checks of the uncommitted work (2026-10-19, Windows)

Run on the owner's Windows laptop with `cargo +stable-x86_64-pc-windows-gnu`
and the five per-format engine DLLs copied to `build/engines` (each
`<KIND>_CORE_LIB_PATH` pointing there). The PDF engine cannot link on
this machine (`getrandom` 0.3 and `windows-sys` 0.61 need `dlltool`), so
there is no `pdf_ffi.dll`; `cargo check` passes for it.

| Check | Result |
| --- | --- |
| `doc_common`, `cargo test --workspace --release --exclude doc_layout --exclude doc_pdf` | all pass; the `doc_xml` doctest and the two excluded crates are blocked by antivirus ("Access is denied") |
| Sheet engine, release | 87 + 4 mutation + 4 + 3 pass |
| Word engine, release | 31 + 4 mutation + 2 pass |
| Text engine, release | 96 + 3 mutation + 8 FFI pass (the last two run directly, antivirus blocked cargo starting them) |
| Slide engine, release | 36 pass (run directly, as above) |
| Archive engine, release | 16 pass; 3 need `python3`, and Extract all of 6,000 same-named entries took 26 s against a 5 s limit (Windows file creation under Defender; numbering is already linear) |
| `flutter analyze` | 25 issues, the same old ones in `scripts/run_pvs_test.dart` and `test/pvs_pdf_test.dart` |
| `flutter test` (five engines loaded) | 741 pass, 10 skipped, 79 fail |

All 79 app failures are this machine's, not the code's: backslash paths
in tests that build expected paths with `/` (library service and screen,
PDF lifecycle, rename persistence, scan edit, recent strip, tools,
archive screen, markup view), the missing `pdf_ffi.dll` (merge and split,
PDF preview save, scan camera, library thumbnails) and the absent corpus
(`pvs_pdf_test`). Every suite this work touched passes: the editor
screens, `test/accessibility/` (including the new editor set at every
text scale and theme), drafts, backups, engine backups and Firebase
exit reports. A Linux or Mac run of the full suite is still owed.

## Work pending in the October checkout

The owner asked for nothing to be committed. The working tree of the app,
`packages/doc_common` and five engine submodules (text, sheet, word,
slide, archive; the PDF engine has only new tests and a release profile)
holds waves 2 and 3. The unfinished Word patch that used to sit in
`docs/wip/` was superseded and deleted. To commit when the owner asks:
inside each engine on `main` first (one plain sentence each, see
`git log`), then the app with the gitlinks.

- **B5 Word, B6 Sheet, B7 Slide, B8 Text and archive:** done (see
  "Changed since the engine guides were written" above and PLAN.md's
  progress log for 2026-10-19).
- **B9:** `doc_testkit` (no dependencies) and mutation tests with fixed
  seeds in five shared crates and every per-format engine
  (`tests/mutate.rs`): the readers never panic or hang on mutated
  files, unedited saves are byte-identical entry for entry, untouched
  parts are copied raw, extraction never writes outside its folder. The
  PDF engine has its own mutator (`pdf_ffi/tests/mutate.rs`), which only
  type-checks here. `scripts/verify_engines.py` runs `fuzz` and `sweep`.
- **B10:** drafts in four editors and a Backups screen (above);
  accessibility labels for the sheet grid ("A1, Rice"), slide stage,
  document end space and list, 48 dp style and size chips, the PDF
  viewer's pages ("Page 3 of 12") and readable active PdfEdit tool
  labels; `test/accessibility/editor_screens_test.dart` covers the
  editors at text scales 1.0 to 2.0 in both themes.
- **Release configuration:** `firebase-crashlytics-ndk` with
  `nativeSymbolUploadEnabled` and `ndk.debugSymbolLevel = "SYMBOL_TABLE"`
  in the release build type; `debug = "line-tables-only"` in every
  engine's release profile (the committed PDF `jniLibs` grow when
  rebuilt); low-memory and excessive-resource exits since the last launch
  reported as non-fatal events (`MainActivity` channel
  `com.yourmateapps.pdfhelper/diagnostics`, `FirebaseService`); a privacy
  policy draft in [privacy-policy-draft.md](privacy-policy-draft.md).
  Firebase Analytics (`firebase_analytics`, `AnalyticsService`) tracks
  document types and user actions offline without personal data.
  The version is bumped to `5.0.0+5`. The Tools tab and header are renamed
  to "PDF Tools".
- **Owner's phone feedback (2026-10-20):** an Enter button in the Word,
  text and slide toolbars and Enter (not Next) on the sheet formula
  bar's keyboard; complex-script shaping for exports and page view
  (`doc_font` `otl.rs` and `shape.rs`, clusters and bidi order in
  `doc_layout`, marks off the baseline and CID-keyed CFF codes in
  `doc_pdf`). Still to check on a phone: Telugu, Hindi and Arabic Word
  documents in page view against Android's Noto fonts.
- **Sheet resizing and formula bar (2026-10-20):** drag heading borders
  (`SheetGrid.onResize`, live preview through `AxisMetrics.withSizes`),
  a step-by-step resize sheet, and an expandable formula bar ("fx").
  `_apply` now reloads the layout after layout-only ops (`_layoutOps`).
  Still to check on a phone: dragging a border with a finger.
- **Dark theme readability (2026-10-20):** document colours shown on the
  app's dark surfaces go through `lib/utils/readable_color.dart`
  (`readableOn`, `textOn`, `darkThemeFill`): the sheet grid's text,
  fills and borders; Word's toolbar accent. The Word page wraps its
  content in `DocLook.onPaper` (a light theme and dark ink). Swatches use
  `AppColors.swatchBorder`. The light theme shows files' colours as they
  are.
- **Broad format opening & Office HTML/XML exports (2026-11-28):**
  `sheet_core` (`cedb391`) now reads HTML/MHTML spreadsheet exports (such
  as web-portal `.xls` tables with inline/`<style>` CSS and merges),
  Excel 2003 SpreadsheetML XML, and CSV/TSV saved as `.xls` (all imported
  non-destructively, saved as `.xlsx`). `word_core` (`fc1992d`) now reads
  HTML/MHTML and Word 2003 XML saved as `.doc`/`.xml`/`.html`, plus
  whitespace-prefixed RTF. `slide_core` (`4592472`) fixed the
  `application/vnd.oasis.opendocument` ODP content-detection typo.
  `DocKind`, `DocumentRouter`, `AndroidManifest.xml`, and `MainActivity.kt`
  now cover all advertised extensions/MIME types (including WPS `.et`,
  `.avif`/`.jfif`/`.tiff`/`.ico`, `.xml`/`.mht`, encrypted OOXML intents,
  and full `content://` header sniffing).
- **On-device Gemma 4 E2B ML pipeline (2026-11-29):** added the fresh,
  self-contained training, evaluation, and LiteRT-LM export pipeline in
  `ml/gemma4_e2b/` with full documentation in
  [GEMMA4_E2B_ML_PIPELINE.md](GEMMA4_E2B_ML_PIPELINE.md). Trains
  `google/gemma-4-E2B-it-qat-q4_0-unquantized` in full BF16 LoRA (`r=32`,
  `α=64`, 1 epoch, assistant-only loss masking, dynamic 3-GPU `max_memory`
  with zero CPU spill) on a 50/50 mix of real Hugging Face replay data
  (Aya, SmolTalk, SQuAD v2) and DocHelper's 11 Rust/web tools (create &
  modify all file types). Verified on `A:\gemma4_e2b`: `eval_loss = 0.5237`,
  `87.58%` token accuracy, and **25/25** live eval checks passing on
  `stage1_merged_bf16`, ready for `.litertlm` export and app integration.
- **One AI button (2026-11-30):** the home screen floats one
  button over every tab that opens the AI assistant's chat; on Scan it
  sits just above the camera controls (`ConvertScreen.floatingButton`).
  Files' New or import moved from its floating button into the one menu
  at the end of its bar, with Search, list or grid, Look for new files
  and sorting.
  Still to check on the emulator: the button's place on each tab, and on
  Scan at the largest text size.
- **AI on document screens, formatted answers, chat history (2026-11-30):** an "Ask AI" button over the PDF viewer and the four
  editors (`lib/widgets/ask_ai.dart`); unsaved changes are saved first,
  and an editor opens its file again in place when the AI changed it
  (`lib/widgets/reopenable_document.dart`). Answers are drawn from their
  Markdown (`lib/widgets/chat_markdown.dart`). Chats are kept in the
  app's support folder (`lib/ai/ai_chat_store.dart`) and reopened from
  "Previous chats" (`lib/screens/ai_chats_screen.dart`), carrying on with
  a recap of earlier turns. Still to check on the emulator: the button's
  place on each editor, and a reopened chat's answers with Gemma loaded.

## What to do next, in order

The batches are specified in [PHASE10_PLAN.md](PHASE10_PLAN.md): each has
its items, evidence, files and how to verify it. A batch is done when its
hostile inputs are bounded (time, memory, a 512 KiB stack), ordinary files
behave exactly as before, and its checks pass.

**Deferred checks** (could not run on the Windows laptop; run them on
Linux or the Mac before release):

- the corpus: B0's downloads, `test/pvs_pdf_test.dart`, the
  `wordcli`/`sheetcli`/`slidecli` corpus runs, `verify_engines.py sweep`
  and corpus-seeded mutation runs;
- LibreOffice round trips of saved files (`soffice` not installed);
- memory limits through `prlimit` or `VmHWM` (Linux only);
- the PDF engine's tests (about 570, plus the new mutator) and every
  screen test that loads `pdf_ffi`;
- the archive tests that run `python3`, and the 6,000-entry timing test
  off Windows;
- `doc_layout`, `doc_pdf` and the `doc_xml` doctest (antivirus blocks them
  here);
- `check_android_native.py` on an APK (no `python3` here). The five
  per-format engines were built for Android on Windows with `cargo-ndk`
  4.1.2 and NDK 28.2 (`cargo +stable-x86_64-pc-windows-gnu ndk -t
  arm64-v8a -t armeabi-v7a -t x86_64 -o <pkg>/android/src/main/jniLibs
  build -p <kind>_ffi --release`), and the Gradle preflight accepts them;
- the full `flutter test` without the Windows path failures.

**Still to build:** drafts for PDF fill-and-sign (pending items as JSON),
and making the tests' expected paths separator-neutral so the suite runs
on Windows.

**Left for the owner:** choose the `versionCode` and bump to 4.0.0; make a
signed release build on the Mac; rebuild the macOS PDF binary;
the device rounds (emulator `pdfhelper_api36_16kb`, API 24, 28 and 29, a
32-bit phone, his father's phone); open saved files in real Office; host
the privacy policy and submit the All-files-access declaration; review
and commit everything; delete the stale branches; create
`koundinyalanka1/doc_common`.

The numbered list below is the order as it stood before this session;
items 1 and 2 are now done in the working tree.

0. **B0 never ran:** `test_corpus/office` is empty, so there are no
   Word, Excel or PowerPoint files in the corpus. Either run
   `GITHUB_TOKEN=... python3 scripts/download_office_corpus.py` first (the
   GitHub API rate-limits shared addresses), or make files with
   `soffice --headless --convert-to docx|doc|rtf|odt|xlsx|xls|ods|pptx|ppt|odp`
   from LibreOffice's own samples for the batches' corpus checks.
1. **Wave 2, one batch per engine** (independent of each other):
   - Done on 2026-10-18 and 19 (PLAN.md's log): B7 items 1, 2 and 6, B6
     items 3, 6, 7 and 13, B8 item 4, and part of B5 items 1, 4, 6 and 11,
     B6 item 9, B7 items 3, 5 and 9 and B8 items 3 and 5.
   - **B5 Word** (done in the working tree; the patch once kept here was
     superseded): clamp the counts still
     unclamped (the PDF column sum), NaN lengths, recursion, Word 97
     import amplification (its pictures are budgeted already), RTF grid
     spans by binary search; lookups by
     id, queries off the UI isolate, table windowing, `save_verified` with
     Word's check, picture decode size, row splitting in PDF export.
   - **B6 Sheet** (the largest, four parts): formula operator chains,
     nested evaluation and range broadcasting; function loops and lookup
     speed; array formulas, a phone cell budget and saving in the readers
     and FFI; then structural edits and the screen.
   - **B7 Slide**: clamp list numbering, cap group and list nesting,
     bound PowerPoint 97 import and undo memory, `save_verified` with the
     deck's check; saving and pictures off the UI isolate.
   - **B8 Text and archive**: lossless text round trip (including
     `doc_encoding`'s nine code pages), JSON formatting caps, calls off
     the UI isolate, Extract all with thousands of same-named entries.
   - Shared by the four editor engines. Done: saves through
     `doc_ffi::save_verified` with each engine's check;
     `<kind>_set_backup_dir`, set by the app at start-up
     (`EngineBackups`); stale temporary files swept from the app's own
     folders (`text_remove_stale_temp_files`). Left: report too-large
     parts and XML as `TOO_LARGE` (parts read through `doc_opc` arrive as
     `OpcError::Zip(ZipError::TooLarge(part))`; word and slide map those,
     sheet does not, and word's own `XmlError`s become `CORRUPT`); show a
     note when `Package::duplicate_parts()` is not empty; a screen to
     restore a backup.
2. **Wave 3:** B9 corpus sweeps and in-tree mutation fuzzers per engine;
   B10 draft autosave and crash recovery, and accessibility in every
   editor.
3. **Before any APK:** `bash scripts/build_libs.sh android`. The
   per-format engines' Android binaries are git-ignored and, on this
   machine, older than wave 1's changes to `doc_common`; the Gradle
   preflight refuses a stale one. The PDF engine's committed Android
   binaries are current (rebuilt 2026-10-18).
4. **Device rounds on the owner's Mac** ("Needs the owner's Mac, an
   emulator or a phone" in [PHASE10_PLAN.md](PHASE10_PLAN.md)): rebuild the
   PDF engine's macOS dylib; open every kind of file on the emulator
   `pdfhelper_api36_16kb`; saving in place; process death; memory;
   TalkBack; saved files in real Office.
5. **Owner decisions** ("Owner decisions" in
   [PHASE10_PLAN.md](PHASE10_PLAN.md), each with a proposed default): the
   version (`pubspec.yaml` is bumped to `5.0.0+5`), the privacy policy and
   the All-files-access declaration, Crashlytics NDK, phone budgets and
   backups, armeabi-v7a, `cargo-fuzz`, the git-ignored binaries,
   `doc_common`'s repository, and whether untouched XML must stay
   byte-identical after an edit (decision 1: its Word default, keeping
   each top-level body element's original bytes, is a medium piece of B5
   saving work). Until the owner answers, agents use the proposed
   defaults for budgets, backups, armeabi-v7a and in-tree fuzzers, and
   leave the version, policy, Crashlytics, `cargo-fuzz` and repository
   questions to the owner.
6. **Release**, then after it: a complex-script shaper in `doc_layout`
   (Hindi, Telugu, Tamil in exports), embedded fonts for PDF form text, the
   office corpus sweep.

## How this session ran the work

Phases 9 and 10 were built mostly by orchestrated agents (the Workflow
tool), which the owner allowed explicitly. A new session needs the owner's
say-so again before running workflows (for example "ultracode" or "use a
workflow" in the request), and before its first commit or push: the
owner's rule is to commit or push only when asked (PHASE10_PLAN decision
11). The owner gave the last session standing permission to commit and
push each batch as it passed; that does not carry over.

- **Pattern.** Builder agents on disjoint files in parallel, then one
  adversarial verifier per batch that rebuilds the hostile inputs itself,
  compares ordinary files before and after, and fixes what it proves. The
  orchestrator (the main session) runs every check itself, commits per
  engine, updates PLAN.md, and pushes. Agents never commit.
- **Prompts.** [wip/workflows/phase10-wave1.js](wip/workflows/phase10-wave1.js)
  (done) and [wip/workflows/phase10-wave2a.js](wip/workflows/phase10-wave2a.js)
  (B5 in two parts, B6 in four, a verifier each; stopped early). Their
  shared `COMMON` preamble carries the rules agents need. Waves 2 and 3
  were since finished without them (the patch they assume is gone), so
  treat them as examples of the prompt style only. Paths in them assume
  the checkout is at `/home/user/pdfhelper`.
- **Limits met.** Usage limits cut agents off mid-edit several times;
  resuming the run (`resumeFromRunId`) replays finished agents, and adding
  a "continue from the diff" note to the cut-off prompts only keeps the
  others cached. Two agents at a time suited 4 CPUs. Check `df -h /`
  before big builds.

## Ask AI from scans and citations (2026-12-03)

Ask AI can index recognized text from the PDF viewer or its existing OCR
cache. For an image-only PDF, **Recognize text and ask** reads the original
in memory. Chat OCR also becomes available to Find in the current viewer.
The usual viewer action still lets the reader explicitly keep OCR for later.
The visible page accompanies questions. **Explain this selection** on the
PDF selection toolbar sends the selected words from their actual page.

PDF citation chips return to the page and highlight a quoted passage with
Find. Sheet chips show the sheet name and cell range and select that range.
New chats can suggest questions about forms, notices, slides and workbooks.
The Rust scanner-index render regression compares a synthetic image-only
page with its correctly indexed counterpart pixel for pixel.

The Nandyal scan was recognized and indexed locally. The targeted Flutter
checks cover recognition from chat, highlighting its citation, the selection
toolbar, and worksheet range navigation. The Android smoke test is
`integration_test/document_ai_test.dart`. It uses the selected Gemma model
or the local bundle specified with `--dart-define=DOCHELPER_TEST_MODEL_PATH`.
On the 16 KB API 36 emulator, Gemma answered the 317-rupee fee question
from page 1 and the August 19 follow-up from page 2. LiteRT used the CPU
after GPU initialization failed. The regular debug APK passed the native
library alignment check for all three Android ABIs.

## Questions from the document viewer (2026-12-02)

Ask AI sends cited excerpts from the open document with each conversational
request. General questions sample the document, specific questions retrieve
matches, and a follow-up can retrieve the previous question's subject.
An in-place AI edit refreshes the index before the next question or summary.
The built-in reader also handles the overview suggestions without keyword
matches. Image-only PDFs still need a searchable text layer.

With the native libraries loaded, 39 AI and viewer tests passed. One optional
model-bundle check was skipped. The tests exercise the built-in reader and
inspect the messages sent to a recording tool-capable model. Live Gemma
inference on a device is still outstanding.

## Scanned PDF opening (2026-12-02)

The PDF engine now reads full cross-reference tables that start at 1
but include the reserved object-zero row. Each live object's header must
confirm the shifted number. This kept the Nandyal form's page image
from being discarded. Its original page rendered pixel-for-pixel like a
copy with the index corrected. The engine was rebuilt for Android, iOS
and macOS. The debug APK passed the Android native packaging check.

The supplied PDF opened with visible content in a Flutter viewer test.
The two regression tests and 20 existing viewer tests passed. The PDF Rust workspace
had 577 passes and four failures. All four also failed on the original
engine revision. The designated Android emulator was unavailable on this Mac.

## iPhone build and checks (2026-11-30)

On the Mac, run `bash scripts/build_libs.sh ios --with-pdf` to build all
six Rust XCFrameworks, then `flutter pub get`. CocoaPods links each engine
into its own dynamic plugin framework. The current Flutter SDK warns that
these six plugins will need Swift Package Manager support in a future release.

- All six tests in `integration_test/engines_test.dart` passed on the
  iPhone 18 Pro simulator (iOS 27.2). Repeat with
  `flutter test integration_test/engines_test.dart -d <simulator-id>`.
- The simulator opened a text file and a DOCX handed to the running app.
  A CSV launched the closed app directly into the sheet editor. External
  files are copied into DocHelper's Documents folder. Importing two CSVs
  with the same name preserved both contents, with the second numbered (2).
- `flutter build ios --release --no-codesign` produced an arm64
  `build/ios/iphoneos/Runner.app`. The executable links all six engine
  frameworks and their Dart binding symbols are present in the release build.

The committed simulator `libpdf_ffi.a` has its debug information removed
(`strip -S`): with it the file is 153 MB, over GitHub's 100 MB limit. Do
the same after each iOS rebuild of the PDF engine, before committing.

## Not checked yet

- **Physical iPhone.** Sign and run the device build, check imports from
  iCloud Drive, and exercise AI model download and inference under device
  memory pressure. The app has no increased-memory-limit entitlement.
  Release setup still includes the iOS Firebase configuration,
  production AdMob IDs and the app privacy manifest.
- The Android emulator and phone checks in the phase 10 plan remain open.
- No signed release build; the release smoke test with an AdMob test
  device is open.
- Draft autosave and crash recovery (PLAN §4.7) work in the text, Word,
  sheet and slide editors (uncommitted); PDF fill-and-sign has none yet.
- Phase 9's known gaps: pictures are not listed in Files, 7-Zip and RAR
  are recognised but not opened, HEIC and AVIF go through the phone's own
  codec untried.
- Complex scripts (Indic, Arabic) read correctly on screen but are not
  shaped in exports.
- **On-device AI (2026-11-29, uncommitted Flutter integration):**
  `ml/gemma4_e2b/` training pipeline is committed (`5f43d29`), and the
  winning BF16 checkpoint (`A:\gemma4_e2b\checkpoints\stage1_merged_bf16`)
  passed 25/25 live checks and has now been **exported and verified** as
  `A:\gemma4_e2b\exports\gemma-4-E2B-dochelper-litertlm\dochelper-gemma4-e2b-v1.litertlm`
  (`2,643,034,112` bytes, `dynamic_wi4b32_afp32`, `Supports Function Call: YES`,
  `CPU GPU`, `4096` dynamic context, `2,051 MiB` peak RSS on native LiteRT-LM
  `0.20.0`, SHA-256 `02fea60b08a3f73b8322d13f4e32a87ea0fbb2482113708d21b215bc4f2fb306`)
  with accompanying `model_manifest.json`. The Flutter AI integration
  (`lib/ai/`, `lib/screens/ai_screen.dart`, `lib/screens/ai_models_screen.dart`,
  `test/ai/doc_tools_and_ai_test.dart`) is updated in the working tree with
  native LiteRT-LM `v0.20.0`, Firebase Storage manifest/URL download +
  SHA-256 + container header verification, chunked `.litertlm` import, MTP-off
  tool guardrail, 4-bit defensive tool parsers, and clickable "Open file" tool
  pills (17/17 AI tests passing live with all 5 Rust engines + real 2.64 GB
  bundle check; 5/5 Python parity tests passing). Both
  `dochelper-gemma4-e2b-v1.litertlm` and `model_manifest.json` are uploaded
  to `gs://pdfhelper.firebasestorage.app/ai_models` (verified `HTTP 200 OK`,
  `Accept-Ranges: bytes`, exact byte length `2,643,034,112`) and wired into
  `lib/ai/ai_model_catalog.dart` with automatic Firebase sibling URL
  resolution. Remaining step: smoke-test download & inference on an Android/iOS
  device (see [docs/GEMMA4_E2B_ML_PIPELINE.md](GEMMA4_E2B_ML_PIPELINE.md)).
