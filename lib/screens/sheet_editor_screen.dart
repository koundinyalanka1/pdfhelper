import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../ai/doc_tools.dart';
import '../config/features.dart';
import '../models/doc_kind.dart';
import '../models/office_template.dart';
import '../providers/theme_provider.dart';
import '../services/desktop_files.dart';
import '../services/document_save_service.dart';
import '../services/editor_draft.dart';
import '../services/export_fonts.dart';
import '../services/public_pdf_save_service.dart';
import '../services/recent_files_service.dart';
import '../utils/error_logger.dart';
import '../utils/format_utils.dart';
import '../widgets/desktop_shortcuts.dart';
import '../widgets/sheet/named_function_dialog.dart';
import '../widgets/import_details.dart';
import '../widgets/office_chart.dart';
import '../widgets/ask_ai.dart';
import '../widgets/reopenable_document.dart';
import '../widgets/sheet/sheet_grid.dart';
import '../widgets/sheet/sheet_grid_data.dart';
import 'archive_screen.dart';

/// Spots the keyboard's Enter in a multi-line field (a single line break
/// typed at the cursor), drops it and calls [onEnter] instead. Pasted text
/// keeps its line breaks.
class _EnterCommits extends TextInputFormatter {
  _EnterCommits(this.onEnter);

  final VoidCallback onEnter;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final sel = oldValue.selection;
    if (!sel.isValid) return newValue;
    if (newValue.text != oldValue.text.replaceRange(sel.start, sel.end, '\n')) return newValue;
    scheduleMicrotask(onEnter);
    return oldValue;
  }
}

/// Opens, edits and saves a spreadsheet (XLSX, XLSM, ODS, CSV, TSV) through
/// the spreadsheet engine (`flutter_sheet_core`).
///
/// The engine keeps everything it does not edit (charts, pivot tables,
/// macros, comments) and recalculates only the formulas an edit affects.
///
/// The "Ask AI" button asks the AI about the workbook. When the AI changes
/// it, the editor opens it again in place ([ReopenableDocument]).
class SheetEditorScreen extends StatelessWidget {
  const SheetEditorScreen({
    super.key,
    required this.path,
    this.title,
    this.isNew = false,
    this.template,
    this.sourceRange,
  });

  /// The file. For a new workbook, where its first save goes.
  final String path;
  final String? title;

  /// Start a new, empty workbook instead of reading [path].
  final bool isNew;
  final OfficeTemplate? template;
  final String? sourceRange;

  @override
  Widget build(BuildContext context) => ReopenableDocument(
    path: path,
    // Opened again, the file exists even if it began as a new workbook;
    // the name given stays while the file stays where it was.
    builder: (path, reopened) => _SheetEditor(
      path: path,
      title: path == this.path ? title : null,
      isNew: isNew && !reopened,
      template: template,
      sourceRange: sourceRange,
    ),
  );
}

/// The editor itself, built again when the file is opened again.
class _SheetEditor extends StatefulWidget {
  const _SheetEditor({
    required this.path,
    this.title,
    this.isNew = false,
    this.template,
    this.sourceRange,
  });

  final String path;
  final String? title;
  final bool isNew;
  final OfficeTemplate? template;
  final String? sourceRange;

  @override
  State<_SheetEditor> createState() => _SheetEditorScreenState();
}

enum _UnsavedChoice { save, discard }

/// The date order of the device's locale.
SheetDateOrder deviceDateOrder() {
  final locale = WidgetsBinding.instance.platformDispatcher.locale;
  return switch (locale.countryCode) {
    'US' || 'PH' || 'FM' || 'MH' || 'PW' => SheetDateOrder.mdy,
    'CN' || 'JP' || 'KR' || 'TW' || 'HU' || 'LT' || 'SE' => SheetDateOrder.ymd,
    _ => SheetDateOrder.dmy,
  };
}

class _SheetEditorScreenState extends State<_SheetEditor> {
  static const Color _accent = Color(0xFF21A366);

  SheetBook? _book;
  WorkbookInfo? _info;
  SheetGridData? _data;
  final _grid = SheetGridController();
  String? _error;
  bool _loading = true;
  bool _saving = false;

  /// A long engine call (a structural edit, undo, redo, recalculation) is
  /// running on a background isolate; other edits wait for it.
  bool _busy = false;
  late String _workingPath = widget.path;
  late bool _neverSaved = widget.isNew;

  /// Recovery copies of unsaved changes.
  EditorDraft _draft = EditorDraft.none;

  /// Opened from a recovery copy: unsaved until the next save.
  bool _restored = false;

  final _formula = TextEditingController();
  final _formulaFocus = FocusNode();
  bool _editing = false;

  /// The formula bar shows several lines, for long values and formulas.
  bool _formulaExpanded = false;

  /// Keeps the formula field (and its focus) as it moves to its own line.
  final _formulaFieldKey = GlobalKey();
  CellDetail? _detail;
  List<String> _functions = const [];
  String _status = '';

  bool _findOpen = false;
  final _findController = TextEditingController();
  final _replaceController = TextEditingController();
  List<({int sheet, int row, int col})> _found = const [];
  int _foundIndex = -1;

  /// Copied cells, to paste with formulas moved; and the text put on the
  /// clipboard, to recognise our own copy.
  ({int sheet, CellRange range, bool cut, String text})? _clip;

  AppColors _colors = AppColors(false);

  String get _name => _convertedPath == null &&
          (DesktopFiles.active == null || _workingPath == widget.path)
      ? widget.title ?? documentDisplayName(widget.path)
      : documentDisplayName(_workingPath);
  int get _sheet => _info?.active ?? 0;

  @override
  void initState() {
    super.initState();
    _grid.addListener(_onGridChanged);
    _formulaFocus.addListener(() {
      if (_formulaFocus.hasFocus && !_editing) setState(() => _editing = true);
    });
    _load();
  }

  @override
  void dispose() {
    _draft.close();
    _book?.close();
    _grid.dispose();
    _formula.dispose();
    _formulaFocus.dispose();
    _findController.dispose();
    _replaceController.dispose();
    super.dispose();
  }

  int get _utcOffset => DateTime.now().timeZoneOffset.inMinutes;

  Future<void> _load() async {
    try {
      final found = widget.isNew
          ? null
          : await EditorDraft.find(widget.path, DocKind.sheet);
      var restore = false;
      if (found != null) {
        if (!mounted) return;
        restore = await EditorDraft.askRestore(context, found, _name);
      }
      final book = widget.isNew
          ? SheetCore.create(
              dateOrder: deviceDateOrder(),
              utcOffsetMinutes: _utcOffset,
            )
          : await SheetCore.open(
              restore ? found!.draft.snapshotPath : widget.path,
              name: restore
                  ? '${DocKind.titleOf(_name)}.${found!.draft.document.format}'
                  : _name,
              dateOrder: deviceDateOrder(),
              utcOffsetMinutes: _utcOffset,
            );
      if (!mounted) {
        book.close();
        return;
      }
      _book = book;
      if (widget.isNew) widget.template?.populateSheet(book);
      _restored = restore;
      _openedFromDraft = restore;
      _functions = SheetCore.functionNames();
      _refreshInfo();
      _showSheet(_info!.active);
      setState(() => _loading = false);
      if (widget.sourceRange case final source?) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showSourceRange(source);
        });
      }
      final warnings = _info!.warnings;
      if (warnings.isNotEmpty) _snack(warnings.first);
      if (!widget.isNew) _startDraft(found, restore);
    } on SheetCoreException catch (e) {
      logDocumentError('SheetEditor.open', e, path: widget.path);
      if (mounted) {
        setState(() {
          _error = e.code == 'ENCRYPTED'
              ? 'This spreadsheet is protected with a password. Opening '
                    'password-protected spreadsheets is not supported yet.'
              : e.message;
          _loading = false;
        });
      }
    } catch (e, stack) {
      logDocumentError('SheetEditor.open', e, path: widget.path, stack: stack);
      if (mounted) {
        setState(() {
          _error = 'The spreadsheet engine could not start: $e';
          _loading = false;
        });
      }
    }
  }

  void _refreshInfo() {
    final book = _book;
    if (book == null) return;
    _info = book.info();
  }

  void _startDraft(DraftRecovery? found, bool restored) {
    final format = _saveFormat.code;
    _draft = EditorDraft.start(
      path: _workingPath,
      kind: DocKind.sheet,
      format: format,
      found: found,
      restored: restored,
      writer: (path) async {
        final book = _book;
        if (book == null) throw StateError('The spreadsheet is closed.');
        await book.writeCopy(path, SheetFormat.forName('x.$format') ?? SheetFormat.xlsx);
      },
    );
    if (_dirty) _draft.changed();
  }

  /// An engine panic left the workbook unusable (the engine refuses it, so
  /// a half-made change is never saved). Reopen it from the newest recovery
  /// copy, or from the file, so editing can go on.
  Future<void> _recoverFromPanic() async {
    final old = _book;
    if (old == null) return;
    final snapshot = _draft.latestPath;
    final source = snapshot ?? (_neverSaved ? null : _workingPath);
    _book = null;
    old.close();
    try {
      final book = source == null
          ? SheetCore.create(dateOrder: deviceDateOrder(), utcOffsetMinutes: _utcOffset)
          : await SheetCore.open(
              source,
              name: snapshot == null
                  ? _name
                  : '${DocKind.titleOf(_name)}.${DocKind.extensionOf(snapshot)}',
              dateOrder: deviceDateOrder(),
              utcOffsetMinutes: _utcOffset,
            );
      if (!mounted) {
        book.close();
        return;
      }
      _book = book;
      _restored = snapshot != null;
      _openedFromDraft = _openedFromDraft || snapshot != null;
      _refreshInfo();
      _showSheet(math.min(_sheet, _info!.sheets.length - 1));
      setState(() {});
      _snack(
        snapshot == null
            ? 'Something went wrong with that change, so the spreadsheet was reopened from the saved file.'
            : 'Something went wrong with that change, so the spreadsheet was reopened from its recovery copy. The last few changes may be missing.',
      );
    } catch (e, stack) {
      logDocumentError('SheetEditor.recover', e, path: _workingPath, stack: stack);
      if (mounted) setState(() => _error = 'The spreadsheet could not be reopened: $e');
    }
  }

  /// Show an engine refusal, or recover from an engine panic.
  void _engineError(String what, SheetCoreException e) {
    logError('SheetEditor.$what', e);
    if (e.code == 'PANIC') {
      unawaited(_recoverFromPanic());
    } else {
      _snack(e.message);
    }
  }

  void _showSheet(int index) {
    final book = _book!;
    final info = _info!;
    _data = SheetGridData(book, index, info.sheets[index]);
    _grid
      ..scrollX = 0
      ..scrollY = 0
      ..select(0, 0);
    _loadDetail();
  }

  bool get _dirty => (_info?.modified ?? false) || _restored;

  void _snack(String message) {
    if (!mounted) return;
    showEditorMessage(context, message);
  }

  // -------------------------------------------------------------- selection

  void _onGridChanged() {
    // Repaints come through the controller; nothing else to do here.
  }

  void _onSelectionChanged() {
    if (_editing) _commit(move: false);
    _loadDetail();
  }

  void _loadDetail() {
    final book = _book;
    if (book == null) return;
    final detail = book.cell(_sheet, _grid.activeRow, _grid.activeCol);
    _detail = detail;
    if (!_editing) _formula.text = detail.edit;
    _updateStatus();
    if (mounted) setState(() {});
  }

  void _updateStatus() {
    final book = _book;
    final s = _grid.selection;
    if (book == null || (s.rows == 1 && s.cols == 1)) {
      _status = '';
      return;
    }
    final ref = _rangeRef(s);
    try {
      final count = book.evaluate(_sheet, 0, 0, 'COUNT($ref)');
      if (count == '0') {
        final all = book.evaluate(_sheet, 0, 0, 'COUNTA($ref)');
        _status = 'Count: $all';
        return;
      }
      final sum = book.evaluate(_sheet, 0, 0, 'SUM($ref)');
      final avg = book.evaluate(_sheet, 0, 0, 'AVERAGE($ref)');
      _status = 'Sum: $sum   Average: $avg   Count: $count';
    } on SheetCoreException {
      _status = '';
    }
  }

  /// A1 text for a selection, with whole rows and columns as `A:A`, `3:3`.
  String _rangeRef(CellRange s) {
    final wholeCols = s.r0 == 0 && s.r1 == SheetGridData.maxRows - 1;
    final wholeRows = s.c0 == 0 && s.c1 == SheetGridData.maxCols - 1;
    if (wholeCols && wholeRows) return 'A:XFD';
    if (wholeCols) return '${columnName(s.c0)}:${columnName(s.c1)}';
    if (wholeRows) return '${s.r0 + 1}:${s.r1 + 1}';
    return s.toString();
  }

  // ---------------------------------------------------------------- editing

  /// Edits that change only a sheet's layout. The engine reports no
  /// changed cells for them, so the grid reloads its sizes and merges.
  static const _layoutOps = {'colWidth', 'rowHeight', 'hideRows', 'hideCols', 'merge', 'unmerge', 'freeze'};

  /// Apply an edit and refresh what it changed. Returns false when the
  /// engine refused it (the reason is shown).
  bool _apply(Map<String, Object?> op) {
    final book = _book;
    final data = _data;
    if (book == null || data == null) return false;
    try {
      final result = book.apply(op);
      _afterEdit(result, layout: _layoutOps.contains(op['op']));
      return true;
    } on SheetCoreException catch (e) {
      _engineError('apply', e);
      return false;
    }
  }

  Future<bool> _applyAsync(Map<String, Object?> op) async {
    final book = _book;
    if (book == null || _busy) return false;
    setState(() => _busy = true);
    try {
      final result = await book.applyAsync(op);
      if (!mounted) return false;
      _afterEdit(result, layout: _layoutOps.contains(op['op']));
      return true;
    } on SheetCoreException catch (e) {
      _engineError('applyAsync', e);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Run an undo, redo or recalculation off the UI isolate with the busy
  /// bar showing; refresh what it changed.
  Future<SheetEditResult?> _whileBusy(
    String what,
    Future<SheetEditResult?> Function(SheetBook book) run,
  ) async {
    final book = _book;
    if (book == null || _busy) return null;
    setState(() => _busy = true);
    try {
      final result = await run(book);
      if (!mounted) return null;
      if (result != null) _afterEdit(result);
      return result;
    } on SheetCoreException catch (e) {
      _engineError(what, e);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _afterEdit(SheetEditResult result, {bool layout = false}) {
    _draft.changed();
    final previous = _info;
    _refreshInfo();
    final info = _info!;
    if (result.structure ||
        previous == null ||
        previous.sheets.length != info.sheets.length ||
        previous.active != info.active) {
      if (_sheet >= info.sheets.length) {
        _apply({'op': 'setActive', 'sheet': info.sheets.length - 1});
        _refreshInfo();
      }
      final keep = (_grid.selection, _grid.activeRow, _grid.activeCol, _grid.scrollX, _grid.scrollY);
      _data = SheetGridData(_book!, _sheet, _info!.sheets[_sheet]);
      _grid
        ..scrollX = keep.$4
        ..scrollY = keep.$5
        ..selectRange(keep.$1, activeRow: keep.$2, activeCol: keep.$3);
    } else {
      _data!.info = info.sheets[_sheet];
      _data!.invalidate(result);
      if (result.all) {
        _data!.clear(layout: true);
      } else if (layout) {
        _data!.reloadLayout();
      }
    }
    if (result.circular.isNotEmpty) {
      final c = result.circular.first;
      _snack(
        'A formula refers to its own cell (${cellName(c.row, c.col)}), '
        'so it cannot be worked out. Its last value is kept.',
      );
    }
    _loadDetail();
    _grid.changed();
  }

  void _startEditing({String? replaceWith}) {
    final detail = _detail;
    if (detail?.array == true) {
      _snack("This cell is part of an array formula, which can't be changed here.");
      return;
    }
    setState(() => _editing = true);
    if (replaceWith != null) {
      _formula.text = replaceWith;
    }
    _formula.selection = TextSelection.collapsed(offset: _formula.text.length);
    _formulaFocus.requestFocus();
  }

  void _cancelEditing() {
    setState(() => _editing = false);
    _formula.text = _detail?.edit ?? '';
    _formulaFocus.unfocus();
  }

  /// Put the formula bar's text into the active cell; [move] goes down (or
  /// right) like Enter (or Tab).
  void _commit({bool move = true, bool right = false}) {
    if (!_editing) return;
    final text = _formula.text;
    if (text != (_detail?.edit ?? '')) {
      final ok = _apply({
        'op': 'set',
        'sheet': _sheet,
        'row': _grid.activeRow,
        'col': _grid.activeCol,
        'input': text,
      });
      if (!ok) return;
    }
    setState(() => _editing = false);
    if (move) {
      _grid.select(_grid.activeRow + (right ? 0 : 1), _grid.activeCol + (right ? 1 : 0));
      _ensureVisible();
      _loadDetail();
      _startEditing();
    } else {
      _formulaFocus.unfocus();
    }
  }

  void _ensureVisible() {
    final data = _data;
    if (data == null) return;
    final z = _grid.zoom;
    final freeze = data.info.freeze;
    final fx = data.cols.start(freeze?.col ?? 0) * z;
    final fy = data.rows.start(freeze?.row ?? 0) * z;
    final r = _grid.activeRow, c = _grid.activeCol;
    if (c >= (freeze?.col ?? 0)) {
      final left = data.cols.start(c) * z - fx;
      final right = data.cols.start(c + 1) * z - fx;
      if (left < _grid.scrollX) _grid.scrollX = left;
      if (right > _grid.scrollX + _grid.viewport.width) {
        _grid.scrollX = right - _grid.viewport.width;
      }
    }
    if (r >= (freeze?.row ?? 0)) {
      final top = data.rows.start(r) * z - fy;
      final bottom = data.rows.start(r + 1) * z - fy;
      if (top < _grid.scrollY) _grid.scrollY = top;
      if (bottom > _grid.scrollY + _grid.viewport.height) {
        _grid.scrollY = bottom - _grid.viewport.height;
      }
    }
    _grid.scrollX = math.max(0, _grid.scrollX);
    _grid.scrollY = math.max(0, _grid.scrollY);
    _grid.changed();
  }

  /// The function name being typed at the end of a formula, if any.
  String? get _typedFunction {
    final t = _formula.text;
    if (!_editing || !t.startsWith('=')) return null;
    final cursor = _formula.selection.baseOffset.clamp(0, t.length);
    final before = t.substring(0, cursor);
    final match = RegExp(r'([A-Za-z_][A-Za-z0-9._]*)$').firstMatch(before);
    if (match == null) return null;
    final word = match.group(1)!;
    if (RegExp(r'^[A-Za-z]{1,3}[0-9]+$').hasMatch(word)) return null;
    return word;
  }

  void _insertFunction(String name) {
    final t = _formula.text;
    final cursor = _formula.selection.baseOffset.clamp(0, t.length);
    final typed = _typedFunction ?? '';
    final start = cursor - typed.length;
    final text = '${t.substring(0, start)}$name(${t.substring(cursor)}';
    _formula.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: start + name.length + 1),
    );
    setState(() {});
  }

  // ----------------------------------------------------------------- styles

  Map<String, Object?> _rangesOp(String op, [Map<String, Object?>? extra]) => {
    'op': op,
    'sheet': _sheet,
    'ranges': [_clipped(_grid.selection).toJson()],
    ...?extra,
  };

  /// A selection with whole rows or columns cut to the used part.
  CellRange _clipped(CellRange s) => s;

  CellStyleInfo? get _activeStyle {
    final data = _data;
    final detail = _detail;
    if (data == null || detail == null) return null;
    return data.style(detail.style);
  }

  void _format(Map<String, Object?> patch) {
    _commit(move: false);
    _apply(_rangesOp('format', {'patch': patch}));
  }

  Future<void> _pickColor({required bool fill}) async {
    const palette = [
      0x000000, 0x434343, 0x666666, 0x999999, 0xCCCCCC, 0xFFFFFF,
      0xC00000, 0xFF0000, 0xFFC000, 0xFFFF00, 0x92D050, 0x00B050,
      0x00B0F0, 0x0070C0, 0x002060, 0x7030A0, 0xF4B183, 0xFFE699,
      0xC5E0B4, 0xBDD7EE, 0xD9D2E9, 0xFCE4D6, 0xE2EFDA, 0xDDEBF7,
    ];
    final chosen = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) {
        final colors = AppColors.of(ctx);
        return ColoredBox(
          color: colors.cardBackground,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fill ? 'Fill colour' : 'Text colour',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final c in palette)
                        InkWell(
                          onTap: () => Navigator.pop(ctx, c),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Color(0xFF000000 | c),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: colors.swatchBorder),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    icon: const Icon(Icons.format_color_reset_rounded),
                    label: Text(fill ? 'No fill' : 'Automatic'),
                    onPressed: () => Navigator.pop(ctx, -1),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (chosen == null) return;
    final hex = chosen < 0 ? '' : '#${chosen.toRadixString(16).padLeft(6, '0')}';
    _format({fill ? 'fill' : 'color': hex});
  }

  Future<void> _pickNumberFormat() async {
    final order = deviceDateOrder();
    final dateCode = switch (order) {
      SheetDateOrder.mdy => 'm/d/yyyy',
      SheetDateOrder.ymd => 'yyyy-mm-dd',
      SheetDateOrder.dmy => 'dd/mm/yyyy',
    };
    final formats = <(String, String, double)>[
      ('General', 'General', 1234.5),
      ('Number', '#,##0.00', 1234.5),
      ('Indian (lakh, crore)', '[>=10000000]##\\,##\\,##\\,##0.00;[>=100000]##\\,##\\,##0.00;##,##0.00', 1234567.5),
      ('Rupees', '[>=10000000]"₹"##\\,##\\,##\\,##0.00;[>=100000]"₹"##\\,##\\,##0.00;"₹"##,##0.00', 1234567.5),
      ('Currency', '"₹"#,##0.00', 1234.5),
      ('Whole number', '0', 1234.5),
      ('Percent', '0%', 0.125),
      ('Percent (2 places)', '0.00%', 0.125),
      ('Date', dateCode, 46308),
      ('Long date', 'd mmmm yyyy', 46308),
      ('Time', 'h:mm AM/PM', 0.75),
      ('Date and time', '$dateCode h:mm', 46308.75),
      ('Scientific', '0.00E+00', 1234.5),
      ('Text', '@', 1234.5),
    ];
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final colors = AppColors.of(ctx);
        return Material(
          color: colors.cardBackground,
          child: SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(
                      'Number format',
                      style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
                    ),
                  ),
                  for (final (label, code, sample) in formats)
                    ListTile(
                      title: Text(label, style: TextStyle(color: colors.textPrimary)),
                      trailing: Text(
                        SheetCore.formatPreview(sample, code, dateOrder: order).text,
                        style: TextStyle(color: colors.textSecondary),
                      ),
                      onTap: () => Navigator.pop(ctx, code),
                    ),
                  ListTile(
                    leading: const Icon(Icons.exposure_plus_1_rounded),
                    title: Text('More decimal places', style: TextStyle(color: colors.textPrimary)),
                    onTap: () => Navigator.pop(ctx, '+'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.exposure_neg_1_rounded),
                    title: Text('Fewer decimal places', style: TextStyle(color: colors.textPrimary)),
                    onTap: () => Navigator.pop(ctx, '-'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (chosen == null) return;
    if (chosen == '+' || chosen == '-') {
      _format({'decimals': chosen == '+' ? 1 : -1});
    } else {
      _format({'numFmt': chosen});
    }
  }

  Future<void> _pickAlignment() async {
    final s = _activeStyle;
    final chosen = await _menu<String>('Alignment', [
      ('left', Icons.format_align_left_rounded, 'Left'),
      ('center', Icons.format_align_center_rounded, 'Centre'),
      ('right', Icons.format_align_right_rounded, 'Right'),
      ('general', Icons.format_textdirection_l_to_r_rounded, 'Automatic'),
      ('top', Icons.vertical_align_top_rounded, 'Top'),
      ('vcenter', Icons.vertical_align_center_rounded, 'Middle'),
      ('bottom', Icons.vertical_align_bottom_rounded, 'Bottom'),
      ('wrap', Icons.wrap_text_rounded, s?.wrap == true ? 'Stop wrapping text' : 'Wrap text'),
    ]);
    switch (chosen) {
      case 'left' || 'center' || 'right' || 'general':
        _format({'hAlign': chosen});
      case 'top' || 'bottom':
        _format({'vAlign': chosen});
      case 'vcenter':
        _format({'vAlign': 'center'});
      case 'wrap':
        _format({'wrap': !(s?.wrap ?? false)});
    }
  }

  Future<void> _pickBorders() async {
    final chosen = await _menu<String>('Borders', [
      ('all', Icons.border_all_rounded, 'All borders'),
      ('outline', Icons.border_outer_rounded, 'Outside borders'),
      ('bottom', Icons.border_bottom_rounded, 'Bottom border'),
      ('thick', Icons.border_bottom_rounded, 'Thick bottom border'),
      ('none', Icons.border_clear_rounded, 'No borders'),
    ]);
    if (chosen == null) return;
    _format({
      'border': {
        'kind': chosen == 'thick' ? 'bottom' : chosen,
        'style': chosen == 'thick' ? 'medium' : 'thin',
        'color': '#000000',
      },
    });
  }

  Future<T?> _menu<T>(String title, List<(T, IconData, String)> items) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final colors = AppColors.of(ctx);
        return Material(
          color: colors.cardBackground,
          child: SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(title, style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600)),
                  ),
                  for (final (value, icon, label) in items)
                    ListTile(
                      leading: Icon(icon, color: colors.textSecondary),
                      title: Text(label, style: TextStyle(color: colors.textPrimary)),
                      onTap: () => Navigator.pop(ctx, value),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------- operations

  void _autoSum() {
    _commit(move: false);
    final data = _data;
    if (data == null) return;
    final s = _grid.selection;
    bool numeric(int r, int c) => data.cell(r, c)?.kind == 'n';
    if (s.rows == 1 && s.cols == 1) {
      final r = s.r0, c = s.c0;
      var top = r - 1;
      while (top >= 0 && numeric(top, c)) {
        top--;
      }
      String? range;
      if (top < r - 1) {
        range = '${cellName(top + 1, c)}:${cellName(r - 1, c)}';
      } else {
        var left = c - 1;
        while (left >= 0 && numeric(r, left)) {
          left--;
        }
        if (left < c - 1) range = '${cellName(r, left + 1)}:${cellName(r, c - 1)}';
      }
      _startEditing(replaceWith: '=SUM(${range ?? ''})');
      if (range == null) {
        _formula.selection = TextSelection.collapsed(offset: _formula.text.length - 1);
      }
      return;
    }
    // A range: totals under each column.
    final below = s.r1 + 1;
    final cells = <List<String>>[
      [for (var c = s.c0; c <= s.c1; c++) '=SUM(${cellName(s.r0, c)}:${cellName(s.r1, c)})'],
    ];
    _apply({'op': 'setBlock', 'sheet': _sheet, 'row': below, 'col': s.c0, 'rows': cells});
  }

  Future<void> _insertDelete() async {
    final s = _grid.selection;
    final rows = s.rows, cols = s.cols;
    final wholeRows = s.c0 == 0 && s.c1 == SheetGridData.maxCols - 1;
    final wholeCols = s.r0 == 0 && s.r1 == SheetGridData.maxRows - 1;
    final chosen = await _menu<String>('Rows and columns', [
      if (!wholeCols) ('rowAbove', Icons.table_rows_rounded, rows > 1 ? 'Insert $rows rows above' : 'Insert row above'),
      if (!wholeCols) ('rowBelow', Icons.table_rows_rounded, rows > 1 ? 'Insert $rows rows below' : 'Insert row below'),
      if (!wholeRows) ('colLeft', Icons.view_column_rounded, cols > 1 ? 'Insert $cols columns left' : 'Insert column left'),
      if (!wholeRows) ('colRight', Icons.view_column_rounded, cols > 1 ? 'Insert $cols columns right' : 'Insert column right'),
      if (!wholeCols) ('delRows', Icons.delete_sweep_rounded, rows > 1 ? 'Delete $rows rows' : 'Delete row'),
      if (!wholeRows) ('delCols', Icons.delete_sweep_rounded, cols > 1 ? 'Delete $cols columns' : 'Delete column'),
      if (!wholeRows || !wholeCols) ('resize', Icons.open_in_full_rounded, 'Make wider, narrower, taller or shorter'),
      if (!wholeRows) ('width', Icons.width_normal_rounded, 'Column width'),
      if (!wholeCols) ('height', Icons.height_rounded, 'Row height'),
      if (!wholeCols) ('hideRows', Icons.visibility_off_rounded, 'Hide rows'),
      if (!wholeRows) ('hideCols', Icons.visibility_off_rounded, 'Hide columns'),
      ('unhide', Icons.visibility_rounded, 'Unhide rows and columns here'),
    ]);
    switch (chosen) {
      case 'rowAbove':
        await _applyAsync({'op': 'insertRows', 'sheet': _sheet, 'at': s.r0, 'count': rows});
      case 'rowBelow':
        await _applyAsync({'op': 'insertRows', 'sheet': _sheet, 'at': s.r1 + 1, 'count': rows});
      case 'colLeft':
        await _applyAsync({'op': 'insertCols', 'sheet': _sheet, 'at': s.c0, 'count': cols});
      case 'colRight':
        await _applyAsync({'op': 'insertCols', 'sheet': _sheet, 'at': s.c1 + 1, 'count': cols});
      case 'delRows':
        await _applyAsync({'op': 'deleteRows', 'sheet': _sheet, 'at': s.r0, 'count': rows});
      case 'delCols':
        await _applyAsync({'op': 'deleteCols', 'sheet': _sheet, 'at': s.c0, 'count': cols});
      case 'hideRows':
        _apply({'op': 'hideRows', 'sheet': _sheet, 'first': s.r0, 'last': s.r1, 'hidden': true});
      case 'hideCols':
        _apply({'op': 'hideCols', 'sheet': _sheet, 'first': s.c0, 'last': s.c1, 'hidden': true});
      case 'unhide':
        _apply({'op': 'hideRows', 'sheet': _sheet, 'first': math.max(0, s.r0 - 1), 'last': math.min(SheetGridData.maxRows - 1, s.r1 + 1), 'hidden': false});
        _apply({'op': 'hideCols', 'sheet': _sheet, 'first': math.max(0, s.c0 - 1), 'last': math.min(SheetGridData.maxCols - 1, s.c1 + 1), 'hidden': false});
      case 'resize':
        await _showResizer();
      case 'width':
        final current = _data!.columnWidth(_grid.activeCol);
        final w = await _askNumber('Column width', 'Width in characters', current, max: maxColumnChars);
        if (w != null) _apply({'op': 'colWidth', 'sheet': _sheet, 'first': s.c0, 'last': s.c1, 'width': w});
      case 'height':
        final current = _data!.rowHeight(_grid.activeRow);
        final h = await _askNumber('Row height', 'Height in points', current, max: maxRowPoints);
        if (h != null) _apply({'op': 'rowHeight', 'sheet': _sheet, 'first': s.r0, 'last': s.r1, 'height': h});
    }
  }

  /// Steps for the resize sheet: two characters, five points.
  static const double _widthStep = 2;
  static const double _heightStep = 5;

  static String _number(double v) => v.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');

  /// Set the selected columns' width (null: the sheet's default).
  bool _setColumnWidth(double? chars) {
    final s = _grid.selection;
    return _apply({
      'op': 'colWidth',
      'sheet': _sheet,
      'first': s.c0,
      'last': s.c1,
      'width': chars?.clamp(0.5, maxColumnChars),
    });
  }

  /// Set the selected rows' height (null: the sheet's default).
  bool _setRowHeight(double? points) {
    final s = _grid.selection;
    return _apply({
      'op': 'rowHeight',
      'sheet': _sheet,
      'first': s.r0,
      'last': s.r1,
      'height': points?.clamp(1.0, maxRowPoints),
    });
  }

  /// A header border was dragged in the grid.
  void _onResize(bool column, int first, int last, double pixels) {
    if (_editing) _commit(move: false);
    final ok = _apply(
      column
          ? {'op': 'colWidth', 'sheet': _sheet, 'first': first, 'last': last, 'width': columnChars(pixels).clamp(0.5, maxColumnChars)}
          : {'op': 'rowHeight', 'sheet': _sheet, 'first': first, 'last': last, 'height': rowPoints(pixels).clamp(1.0, maxRowPoints)},
    );
    if (!ok) {
      // Drop the drag's preview.
      _data?.reloadLayout();
      _grid.changed();
    }
  }

  /// Make the selected columns wider or narrower and rows taller or
  /// shorter a step at a time, watching the sheet change behind.
  Future<void> _showResizer() async {
    final s = _grid.selection;
    final wholeRows = s.c0 == 0 && s.c1 == SheetGridData.maxCols - 1;
    final wholeCols = s.r0 == 0 && s.r1 == SheetGridData.maxRows - 1;
    final colsName = s.cols == 1 ? 'Column ${columnName(s.c0)}' : 'Columns ${columnName(s.c0)}:${columnName(s.c1)}';
    final rowsName = s.rows == 1 ? 'Row ${s.r0 + 1}' : 'Rows ${s.r0 + 1}:${s.r1 + 1}';
    await showModalBottomSheet<void>(
      context: context,
      barrierColor: Colors.black12,
      builder: (ctx) {
        final colors = AppColors.of(ctx);
        return Material(
          color: colors.cardBackground,
          child: SafeArea(
            child: StatefulBuilder(
              builder: (ctx, setSheet) {
                final data = _data;
                if (data == null) return const SizedBox.shrink();
                final width = data.columnWidth(_grid.activeCol);
                final height = data.rowHeight(_grid.activeRow);
                void run(bool Function() change) {
                  if (change()) setSheet(() {});
                }

                Widget stepper({
                  required String title,
                  required String value,
                  required String less,
                  required String more,
                  required String reset,
                  required IconData lessIcon,
                  required IconData moreIcon,
                  required VoidCallback onLess,
                  required VoidCallback onMore,
                  required VoidCallback onReset,
                }) => ListTile(
                  title: Text(title, style: TextStyle(color: colors.textPrimary)),
                  subtitle: Text(value, style: TextStyle(color: colors.textSecondary)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(tooltip: less, icon: Icon(lessIcon), onPressed: onLess),
                      IconButton(tooltip: more, icon: Icon(moreIcon), onPressed: onMore),
                      IconButton(tooltip: reset, icon: const Icon(Icons.restart_alt_rounded), onPressed: onReset),
                    ],
                  ),
                );

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      title: Text(
                        'Resize',
                        style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        'Tip: drag the border of a column or row heading.',
                        style: TextStyle(color: colors.textTertiary, fontSize: 12),
                      ),
                    ),
                    if (!wholeRows)
                      stepper(
                        title: '$colsName width',
                        value: '${_number(width)} characters',
                        less: 'Narrower',
                        more: 'Wider',
                        reset: 'Default width',
                        lessIcon: Icons.unfold_less_rounded,
                        moreIcon: Icons.unfold_more_rounded,
                        onLess: () => run(() => _setColumnWidth(math.max(0.5, width - _widthStep))),
                        onMore: () => run(() => _setColumnWidth(width + _widthStep)),
                        onReset: () => run(() => _setColumnWidth(null)),
                      ),
                    if (!wholeCols)
                      stepper(
                        title: '$rowsName height',
                        value: '${_number(height)} points',
                        less: 'Shorter',
                        more: 'Taller',
                        reset: 'Default height',
                        lessIcon: Icons.unfold_less_rounded,
                        moreIcon: Icons.unfold_more_rounded,
                        onLess: () => run(() => _setRowHeight(math.max(1, height - _heightStep))),
                        onMore: () => run(() => _setRowHeight(height + _heightStep)),
                        onReset: () => run(() => _setRowHeight(null)),
                      ),
                    const SizedBox(height: 8),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<double?> _askNumber(String title, String label, double initial, {double max = 409}) async {
    final controller = TextEditingController(text: initial.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), ''));
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(controller.text)),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value < 0 || value > max) return null;
    return value;
  }

  Future<void> _freeze() async {
    final freeze = _info!.sheets[_sheet].freeze;
    final chosen = await _menu<String>('Freeze', [
      ('row', Icons.border_top_rounded, 'Freeze top row'),
      ('col', Icons.border_left_rounded, 'Freeze first column'),
      ('here', Icons.grid_on_rounded, 'Freeze rows above and columns left of ${cellName(_grid.activeRow, _grid.activeCol)}'),
      if (freeze != null) ('none', Icons.grid_off_rounded, 'Unfreeze'),
    ]);
    final (row, col) = switch (chosen) {
      'row' => (1, 0),
      'col' => (0, 1),
      'here' => (_grid.activeRow, _grid.activeCol),
      'none' => (0, 0),
      _ => (-1, -1),
    };
    if (row < 0) return;
    _apply({'op': 'freeze', 'sheet': _sheet, 'row': row, 'col': col});
  }

  Future<void> _sort(bool ascending) async {
    _commit(move: false);
    final data = _data;
    if (data == null) return;
    var s = _grid.selection;
    final used = data.info.used;
    if (used == null) return;
    // One cell or a whole column: sort the table around it.
    final single = s.rows == 1 && s.cols == 1;
    final wholeCols = s.r0 == 0 && s.r1 == SheetGridData.maxRows - 1;
    if (single || wholeCols) s = CellRange(0, used.c0, used.r1, used.c1);
    final header = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ascending ? 'Sort A to Z' : 'Sort Z to A'),
        content: Text('Sort rows ${s.r0 + 1} to ${s.r1 + 1} by column ${columnName(_grid.activeCol)}. Does the first row hold headings?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No headings')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('First row is headings')),
        ],
      ),
    );
    if (header == null) return;
    await _applyAsync({
      'op': 'sort',
      'sheet': _sheet,
      'range': s.toJson(),
      'keys': [
        {'col': _grid.activeCol, 'asc': ascending},
      ],
      'header': header,
    });
  }

  Future<void> _clear() async {
    final chosen = await _menu<String>('Clear', [
      ('contents', Icons.backspace_rounded, 'Clear contents'),
      ('formats', Icons.format_clear_rounded, 'Clear formatting'),
      ('all', Icons.delete_outline_rounded, 'Clear everything'),
    ]);
    if (chosen == null) return;
    _apply(_rangesOp('clear', {'what': chosen}));
  }

  String _selectionText() {
    final data = _data!;
    var s = _grid.selection;
    final used = data.info.used;
    if (used != null) {
      s = CellRange(s.r0, s.c0, math.min(s.r1, used.r1), math.min(s.c1, used.c1));
    }
    final lines = <String>[];
    for (var r = s.r0; r <= s.r1 && r - s.r0 < 10000; r++) {
      final fields = <String>[];
      for (var c = s.c0; c <= s.c1 && c - s.c0 < 500; c++) {
        final text = data.cell(r, c)?.text ?? '';
        fields.add(text.contains(RegExp('[\t\n"]')) ? '"${text.replaceAll('"', '""')}"' : text);
      }
      lines.add(fields.join('\t'));
    }
    return lines.join('\n');
  }

  Future<void> _copy({bool cut = false}) async {
    _commit(move: false);
    final text = _selectionText();
    await Clipboard.setData(ClipboardData(text: text));
    _clip = (sheet: _sheet, range: _grid.selection, cut: cut, text: text);
    _snack(cut ? 'Cut. Choose where to paste.' : 'Copied');
  }

  Future<void> _paste({String what = 'all'}) async {
    _commit(move: false);
    final clip = _clip;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (clip != null && (text == null || text == clip.text)) {
      final ok = await _applyAsync({
        'op': 'paste',
        'fromSheet': clip.sheet,
        'from': clip.range.toJson(),
        'toSheet': _sheet,
        'row': _grid.activeRow,
        'col': _grid.activeCol,
        'what': what,
        'cut': clip.cut,
      });
      if (ok && clip.cut) _clip = null;
      return;
    }
    if (text == null || text.isEmpty) return;
    final rows = _parseClipboard(text);
    await _applyAsync({'op': 'setBlock', 'sheet': _sheet, 'row': _grid.activeRow, 'col': _grid.activeCol, 'rows': rows});
  }

  /// Tab- (or comma-) separated text from another app, as rows of entries.
  List<List<String>> _parseClipboard(String text) {
    final delimiter = text.contains('\t') ? '\t' : null;
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    return [
      for (final line in lines.take(100000)) delimiter == null ? [line] : line.split(delimiter),
    ];
  }

  Future<void> _showCellMenu(Offset position) async {
    final chosen = await _menu<String>(_rangeRef(_grid.selection), [
      ('cut', Icons.content_cut_rounded, 'Cut'),
      ('copy', Icons.content_copy_rounded, 'Copy'),
      ('paste', Icons.content_paste_rounded, 'Paste'),
      ('pasteValues', Icons.content_paste_go_rounded, 'Paste values only'),
      ('clear', Icons.backspace_rounded, 'Clear'),
      ('rows', Icons.table_rows_rounded, 'Insert or delete…'),
      ('fillDown', Icons.south_rounded, 'Fill down'),
      ('fillRight', Icons.east_rounded, 'Fill right'),
      ('merge', Icons.call_merge_rounded, 'Merge or unmerge'),
    ]);
    switch (chosen) {
      case 'cut':
        await _copy(cut: true);
      case 'copy':
        await _copy();
      case 'paste':
        await _paste();
      case 'pasteValues':
        await _paste(what: 'values');
      case 'clear':
        await _clear();
      case 'rows':
        await _insertDelete();
      case 'fillDown':
        _apply({'op': 'fill', 'sheet': _sheet, 'range': _grid.selection.toJson(), 'down': true});
      case 'fillRight':
        _apply({'op': 'fill', 'sheet': _sheet, 'range': _grid.selection.toJson(), 'down': false});
      case 'merge':
        _toggleMerge();
    }
  }

  void _toggleMerge() {
    final s = _grid.selection;
    final merged = _data?.mergeAt(s.r0, s.c0);
    if (merged != null && (s.rows == 1 && s.cols == 1 || merged == s)) {
      _apply({'op': 'unmerge', 'sheet': _sheet, 'range': merged.toJson()});
    } else if (s.rows > 1 || s.cols > 1) {
      _apply({'op': 'merge', 'sheet': _sheet, 'range': s.toJson()});
    }
  }

  Future<void> _goTo() async {
    final controller = TextEditingController(text: cellName(_grid.activeRow, _grid.activeCol));
    final target = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Go to cell'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'For example B12'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('Go')),
        ],
      ),
    );
    controller.dispose();
    if (target == null) return;
    final m = RegExp(r'^\$?([A-Za-z]{1,3})\$?([0-9]+)$').firstMatch(target.trim());
    if (m == null) {
      _snack('"$target" is not a cell name.');
      return;
    }
    var col = 0;
    for (final ch in m.group(1)!.toUpperCase().codeUnits) {
      col = col * 26 + (ch - 64);
    }
    final row = int.parse(m.group(2)!) - 1;
    _grid.select(row, col - 1);
    _ensureVisible();
    _loadDetail();
  }

  Future<void> _showSourceRange(String label) async {
    final split = label.lastIndexOf('!');
    if (split < 1) return;
    final sheet = _info!.sheets.indexWhere(
      (s) => s.name == label.substring(0, split),
    );
    final refs = label.substring(split + 1).split(':');
    final start = DocHelperTools.parseA1(refs.first);
    final end = DocHelperTools.parseA1(refs.last);
    if (sheet < 0 || start == null || end == null) return;
    await _switchSheet(sheet);
    if (!mounted) return;
    _grid.selectRange(CellRange(start.row, start.col, end.row, end.col));
    _ensureVisible();
    _loadDetail();
  }

  // ------------------------------------------------------------------ find

  void _runFind() {
    final book = _book;
    final q = _findController.text;
    if (book == null || q.isEmpty) {
      setState(() {
        _found = const [];
        _foundIndex = -1;
      });
      return;
    }
    final found = book.find(q, limit: 5000);
    setState(() {
      _found = found;
      _foundIndex = found.isEmpty ? -1 : 0;
    });
    if (found.isNotEmpty) _showFound();
  }

  void _showFound() {
    final f = _found[_foundIndex];
    if (f.sheet != _sheet) {
      _apply({'op': 'setActive', 'sheet': f.sheet});
      _refreshInfo();
      _showSheet(f.sheet);
    }
    _grid.select(f.row, f.col);
    _ensureVisible();
    _loadDetail();
  }

  void _stepFound(int delta) {
    if (_found.isEmpty) return;
    setState(() => _foundIndex = (_foundIndex + delta) % _found.length);
    _showFound();
  }

  void _replaceAll() {
    final q = _findController.text;
    if (q.isEmpty) return;
    _apply({'op': 'replace', 'sheet': null, 'find': q, 'replace': _replaceController.text});
    _runFind();
  }

  // ----------------------------------------------------------------- sheets

  Future<void> _switchSheet(int index) async {
    _commit(move: false);
    if (index == _sheet) return;
    _apply({'op': 'setActive', 'sheet': index});
    _refreshInfo();
    setState(() => _showSheet(index));
  }

  Future<void> _sheetMenu(int index) async {
    final info = _info!;
    final sheet = info.sheets[index];
    final hidden = info.sheets.where((s) => !s.visible).toList();
    final chosen = await _menu<String>(sheet.name, [
      ('rename', Icons.drive_file_rename_outline_rounded, 'Rename'),
      ('duplicate', Icons.copy_all_rounded, 'Duplicate'),
      if (index > 0) ('left', Icons.chevron_left_rounded, 'Move left'),
      if (index < info.sheets.length - 1) ('right', Icons.chevron_right_rounded, 'Move right'),
      ('hide', Icons.visibility_off_rounded, 'Hide'),
      if (hidden.isNotEmpty) ('unhide', Icons.visibility_rounded, 'Unhide a sheet…'),
      ('delete', Icons.delete_outline_rounded, 'Delete'),
    ]);
    if (!mounted) return;
    switch (chosen) {
      case 'rename':
        final name = await _askText('Rename sheet', sheet.name);
        if (name != null && name != sheet.name) _apply({'op': 'renameSheet', 'sheet': index, 'name': name});
      case 'duplicate':
        if (await _ensureWorkbook()) _apply({'op': 'duplicateSheet', 'sheet': index});
      case 'left':
        _apply({'op': 'moveSheet', 'sheet': index, 'to': index - 1});
      case 'right':
        _apply({'op': 'moveSheet', 'sheet': index, 'to': index + 1});
      case 'hide':
        _apply({'op': 'hideSheet', 'sheet': index, 'hidden': true});
      case 'unhide':
        final pick = await _menu<int>('Unhide', [
          for (var i = 0; i < info.sheets.length; i++)
            if (!info.sheets[i].visible) (i, Icons.visibility_rounded, info.sheets[i].name),
        ]);
        if (pick != null) _apply({'op': 'hideSheet', 'sheet': pick, 'hidden': false});
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Delete "${sheet.name}"?'),
            content: const Text('Formulas on other sheets that use it will show #REF!. You can undo this.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
            ],
          ),
        );
        if (ok == true) _apply({'op': 'deleteSheet', 'sheet': index});
    }
    if (mounted) setState(() {});
  }

  Future<String?> _askText(String title, String initial) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('OK')),
        ],
      ),
    );
    controller.dispose();
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> _undo() async {
    _commit(move: false);
    await _whileBusy('undo', (book) => book.undoAsync());
  }

  Future<void> _redo() async {
    _commit(move: false);
    await _whileBusy('redo', (book) => book.redoAsync());
  }

  // ----------------------------------------------------------------- saving

  /// The format saving writes: the file's own, or for one saved as a new
  /// file, the engine's choice ([WorkbookInfo.saveFormat]).
  SheetFormat get _saveFormat => _needsWorkbookCopy
      ? SheetFormat.xlsx
      : _savesAsNewFile
      ? _info?.saveFormat ?? SheetFormat.xlsx
      : SheetFormat.forName(_workingPath) ?? SheetFormat.xlsx;

  /// Whether saving writes a new file instead of the one opened: formats
  /// the engine reads but cannot write back are saved as a new file in its
  /// save format, next to the app's other edited files. Excel 97-2003 and
  /// WPS workbooks become Excel workbooks (`.xlsx`), and flat OpenDocument
  /// spreadsheets (`.fods`) packaged ones (`.ods`). Files with those names
  /// are never written to, whatever the engine found in them.
  bool get _savesAsNewFile =>
      _needsWorkbookCopy ||
      const {'xls', 'xlt', 'et', 'ett', 'fods', 'sxc', 'xlsb', 'numbers',
        'dbf', 'wk1', 'wks', 'dif', 'slk', 'sylk'}.contains(DocKind.extensionOf(_workingPath)) ||
      !(_info?.writesBack ?? true) ||
      (_openedFromDraft &&
          !const {'xlsx', 'xlsm', 'xltx', 'xltm', 'ods', 'ots', 'csv', 'tsv'}
              .contains(DocKind.extensionOf(_workingPath)));

  /// Opened from a recovery copy, which is always a format the engine
  /// writes: whether the original can be written back goes by its name.
  bool _openedFromDraft = false;

  bool get _delimited => const {'csv', 'tsv'}.contains(DocKind.extensionOf(_workingPath));
  bool _convertToWorkbook = false;
  bool get _needsWorkbookCopy =>
      _delimited && (_convertToWorkbook || (_info?.sheets.length ?? 0) > 1);

  // Convert before the structural edit, so autosaves and recovery also
  // use a multi-sheet format. Cancellation never touches the source.
  Future<bool> _ensureWorkbook() async {
    if (!mounted || _saving || _busy) return false;
    if (!_delimited) return true;
    final convert = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create an Excel copy?'),
        content: const Text('CSV and TSV can hold only one sheet. Continue in a new XLSX file and keep the original unchanged.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create copy')),
        ],
      ),
    );
    if (convert != true || !mounted) return false;
    _convertToWorkbook = true;
    try {
      return await _save() && mounted && !_delimited;
    } finally {
      _convertToWorkbook = false;
    }
  }

  bool get _hasSourcePackage => DocKind.hasSheetPackage(widget.path);

  Future<void> _showImportDetails() async {
    final info = _info;
    if (info == null) return;
    final save = await showImportDetails(
      context,
      source: info.importedFrom ?? DocKind.extensionOf(widget.path),
      destination: _saveFormat.code,
      warnings: info.warnings,
      canSaveCopy: _convertedPath == null && !_saving && !_busy,
    );
    if (save == true && mounted) await _save();
  }

  void _browsePackage() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArchiveScreen(path: widget.path, title: widget.title),
      ),
    );
  }

  String? _convertedPath;

  Future<String> _newCopyPath() async {
    final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/Edited');
    await dir.create(recursive: true);
    final title = DocKind.titleOf(documentDisplayName(_workingPath));
    final extension = _saveFormat.code;
    var file = File('${dir.path}/$title.$extension');
    for (var n = 2; await file.exists(); n++) {
      file = File('${dir.path}/$title ($n).$extension');
    }
    return file.path;
  }

  /// Save, clearing the recovery copy once the file is written.
  bool get _canSave =>
      _book != null && !_busy && !_saving &&
      (_dirty || _editing || _neverSaved ||
          (_info != null && _convertedPath == null && _savesAsNewFile));
  /// Ask the AI about this workbook. It reads and edits the saved file, so
  /// changes (and a new workbook) are saved first; when it changes the
  /// file, the editor opens it again to show its edits.
  Future<void> _askAi() => askAiAboutDocument(
    context,
    path: () => _workingPath,
    onSheetSource: _showSourceRange,
    unsaved: _dirty || _neverSaved,
    save: _save,
  );

  Future<bool> _save() async {
    if (_book == null || _saving) return false;
    _commit(move: false);
    if (_editing) return false;
    final location = context.read<ThemeProvider>().saveLocation;
    setState(() => _saving = true);
    try {
      final previousPath = _workingPath;
      final firstSave = _neverSaved;
      final saved = await _draft.save(() => _saveNow(location));
      if (mounted && saved && (firstSave || previousPath != _workingPath)) {
        _draft.close();
        _openedFromDraft = false;
        _startDraft(null, false);
      }
      return saved;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _saveNow(String location) async {
    final book = _book;
    if (book == null) return false;
    try {
      final target = await DocumentSaveService.editorTarget(
        _workingPath,
        isNew: _neverSaved,
        convertedPath: _savesAsNewFile ? _convertedPath : null,
        convertTo: _savesAsNewFile ? _saveFormat.code : null,
        mobileCopy: _newCopyPath,
      );
      if (target == null || !mounted) return false;
      final warnings = await book.save(target, SheetFormat.forName(target) ?? SheetFormat.xlsx);
      if (_savesAsNewFile) _convertedPath = target;
      _neverSaved = false;
      _restored = false;
      if (target != _workingPath) _workingPath = target;
      await RecentFilesService.markOpened(target);
      _refreshInfo();
      final message = await DocumentSaveService.afterSave(workingPath: target, location: location);
      _snack(warnings.isEmpty ? message : '$message. ${warnings.join(' ')}');
      return true;
    } on DesktopSaveException catch (e) {
      _snack(e.message);
      return false;
    } on SheetCoreException catch (e) {
      logDocumentError('SheetEditor.save', e, path: _workingPath);
      _snack('Could not save: ${e.message}');
      return false;
    } on PublicPdfSaveException catch (e) {
      logError('SheetEditor.publicCopy', e);
      _snack(e.message);
      return true;
    }
  }

  /// Write a copy as [code]: a workbook format, or `pdf`.
  Future<List<String>> _writeAs(SheetBook book, String file, String code) async {
    if (code == 'pdf') {
      await book.exportPdf(
        file,
        fontDirs: exportFontDirs(),
        title: DocKind.titleOf(documentDisplayName(_workingPath)),
      );
      return const [];
    }
    return book.writeCopy(file, SheetFormat.forName('x.$code') ?? SheetFormat.xlsx);
  }

  Future<void> _share({String? as}) async {
    final book = _book;
    if (book == null) return;
    _commit(move: false);
    final code = as ?? _saveFormat.code;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/share');
      await dir.create(recursive: true);
      final title = DocKind.titleOf(documentDisplayName(_workingPath));
      final file = '${dir.path}/$title.$code';
      final warnings = await _writeAs(book, file, code);
      if (warnings.isNotEmpty) _snack(warnings.join(' '));
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file, mimeType: DocKind.mimeTypeOf(file))]),
      );
    } catch (e, stack) {
      logError('SheetEditor.share', e, stack);
      _snack('Could not share: $e');
    }
  }

  Future<void> _saveCopyAs() async {
    _commit(move: false);
    final code = await _menu<String>('Save a copy as', [
      ('xlsx', Icons.table_chart_rounded, 'Excel workbook (.xlsx)'),
      ('ods', Icons.table_chart_outlined, 'OpenDocument spreadsheet (.ods)'),
      ('pdf', Icons.picture_as_pdf_outlined, 'PDF, every sheet (.pdf)'),
      ('csv', Icons.notes_rounded, 'CSV, this sheet only (.csv)'),
    ]);
    if (code == null || !mounted) return;
    final location = context.read<ThemeProvider>().saveLocation;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/export');
      await dir.create(recursive: true);
      final title = DocKind.titleOf(documentDisplayName(_workingPath));
      final file = '${dir.path}/$title.$code';
      final warnings = await _writeAs(_book!, file, code);
      await PublicPdfSaveService.save(
        sourcePath: file,
        displayName: '$title.$code',
        location: location,
        mimeType: DocKind.mimeTypeOf(file),
      );
      _snack([DesktopFiles.active == null ? 'Saved a copy to $location/DocHelper.' : 'Saved a copy.', ...warnings].join(' '));
    } catch (e, stack) {
      logError('SheetEditor.saveCopyAs', e, stack);
      _snack('Could not save a copy: $e');
    }
  }

  Future<void> _onWillLeave() async {
    final choice = await showDialog<_UnsavedChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save your changes?'),
        content: Text('$_name has changes that are not saved yet.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(ctx, _UnsavedChoice.discard), child: const Text('Discard')),
          FilledButton(onPressed: () => Navigator.pop(ctx, _UnsavedChoice.save), child: const Text('Save')),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == _UnsavedChoice.save && !await _save()) return;
    if (choice == _UnsavedChoice.discard) await _draft.discard();
    if (!mounted) return;
    _info = null;
    _restored = false;
    setState(() {});
    Navigator.of(context).pop();
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    _colors = AppColors.of(context);
    return PopScope(
      canPop: !_saving && !_dirty && !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _saving) return;
        if (_editing) {
          if (DesktopFiles.active == null) {
            _cancelEditing();
            return;
          }
          _commit(move: false);
          if (_editing || !_dirty) return;
        }
        _onWillLeave();
      },
      child: editorShortcuts(
        context,
        save: _canSave ? _save : null,
        saveCopy: _book != null && !_busy && !_saving ? _saveCopyAs : null,
        child: Scaffold(
          backgroundColor: _colors.background,
          appBar: _buildAppBar(),
          body: SafeArea(top: false, child: _buildBody()),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    final info = _info;
    final subtitle = info == null
        ? null
        : [
            if (info.importedFrom != null && _convertedPath == null)
              info.importedFrom!.toUpperCase()
            else
              (info.format ?? _saveFormat).code.toUpperCase(),
            if (_dirty) 'Edited',
          ].join(' · ');
    return AppBar(
      backgroundColor: _colors.cardBackground,
      foregroundColor: _colors.textPrimary,
      elevation: 0,
      titleSpacing: 0,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: _colors.textPrimary, fontSize: 17, fontWeight: FontWeight.w600),
          ),
          if (subtitle != null) Text(subtitle, style: TextStyle(color: _colors.textTertiary, fontSize: 12)),
        ],
      ),
      actions: [
        IconButton(
          tooltip: 'Undo',
          icon: const Icon(Icons.undo_rounded),
          onPressed: info?.canUndo == true && !_busy ? _undo : null,
        ),
        IconButton(
          tooltip: 'Redo',
          icon: const Icon(Icons.redo_rounded),
          onPressed: info?.canRedo == true && !_busy ? _redo : null,
        ),
        TextButton(
          onPressed: _canSave ? _save : null,
          child: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Save', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          enabled: _book != null,
          onSelected: (value) => switch (value) {
            'find' => setState(() => _findOpen = !_findOpen),
            'goto' => _goTo(),
            'functions' => _namedFunctions(),
            'details' => _showImportDetails(),
            'package' => _browsePackage(),
            'share' => _share(),
            'shareCsv' => _share(as: 'csv'),
            'sharePdf' => _share(as: 'pdf'),
            'copyAs' => _saveCopyAs(),
            'recalc' => _recalc(),
            'zoomReset' => setState(() {
              _grid.zoom = 1;
              _grid.changed();
            }),
            _ => null,
          },
          itemBuilder: (_) => [
            if (info != null && !info.writesBack && info.warnings.isNotEmpty)
              const PopupMenuItem(value: 'details', child: Text('Import details')),
            if (_hasSourcePackage)
              const PopupMenuItem(value: 'package', child: Text('Browse original package')),
            const PopupMenuItem(value: 'find', child: Text('Find and replace')),
            const PopupMenuItem(value: 'goto', child: Text('Go to cell')),
            if (_saveFormat == SheetFormat.xlsx || _saveFormat == SheetFormat.xlsm)
              PopupMenuItem(value: 'functions', enabled: !_busy && !_saving, child: const Text('Named functions')),
            const PopupMenuItem(value: 'share', child: Text('Share')),
            const PopupMenuItem(value: 'sharePdf', child: Text('Share as PDF')),
            const PopupMenuItem(value: 'shareCsv', child: Text('Share this sheet as CSV')),
            const PopupMenuItem(value: 'copyAs', child: Text('Save a copy as…')),
            const PopupMenuItem(value: 'recalc', child: Text('Recalculate')),
            const PopupMenuItem(value: 'zoomReset', child: Text('Zoom to 100%')),
          ],
        ),
      ],
    );
  }

  Future<void> _recalc() async {
    final r = await _whileBusy('recalc', (book) => book.recalculateAsync());
    if (r != null) _snack('Recalculated');
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator(color: _accent));
    final error = _error;
    if (error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: _colors.textTertiary),
              const SizedBox(height: 12),
              Text(
                'Could not open $_name',
                style: TextStyle(color: _colors.textPrimary, fontSize: 17, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(error, textAlign: TextAlign.center, style: TextStyle(color: _colors.textSecondary)),
              if (_hasSourcePackage) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _browsePackage,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Browse original package'),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(builder: _buildWorkspace);
  }

  Widget _buildWorkspace(BuildContext context, BoxConstraints space) {
    final data = _data!;
    final chart = data.info.chart;
    final content = chart && data.charts.isNotEmpty
        ? ChartGallery(data.charts, key: ValueKey(data), onEdit: _formatChart)
        : chart
        ? Center(
            child: Text(
              'This chart is preserved. A preview is unavailable for this chart type or data source.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _colors.textSecondary),
            ),
          )
        : SheetGrid(
            key: ValueKey(data),
            data: data,
            controller: _grid,
            dark: _colors.isDark,
            onEdit: (_, _) => _startEditing(),
            onMenu: _showCellMenu,
            onSelectionChanged: _onSelectionChanged,
            onResize: _onResize,
          );
    // The keyboard can leave less space than the controls alone require.
    // Keep a usable grid and let the controls scroll only when necessary.
    return CustomScrollView(
      primary: false,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            children: [
              if (_findOpen) _buildFindBar(),
              if (!chart) _buildFormulaBar(space),
              if (_busy)
                const LinearProgressIndicator(
                  minHeight: 3,
                  color: _accent,
                  semanticsLabel: 'Working',
                ),
              if (_editing && _typedFunction != null) _buildFunctionHints(),
            ],
          ),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Column(
            children: [
              // A chart needs room for both rows of its narrow toolbar.
              Expanded(
                child: SizedBox(
                  height: chart ? 160 : 80,
                  // Over the grid, not the toolbar and sheet tabs below it.
                  child: AskAiOverlay(
                    visible:
                        Features.ai &&
                        widget.sourceRange == null &&
                        !_editing &&
                        !_busy &&
                        !_saving,
                    onPressed: _askAi,
                    child: content,
                  ),
                ),
              ),
              if (_status.isNotEmpty)
                Container(
                  width: double.infinity,
                  color: _colors.cardBackground,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Text(_status, style: TextStyle(color: _colors.textSecondary, fontSize: 12)),
                ),
              if (!_editing && !chart) _buildToolbar(),
              _buildTabs(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFormulaBar(BoxConstraints space) {
    final compact = _editing && space.maxWidth < 380;
    final s = _grid.selection;
    final name = s.rows == 1 && s.cols == 1 ? cellName(s.r0, s.c0) : _rangeRef(s);
    final expanded = _formulaExpanded;
    final field = TextField(
      key: _formulaFieldKey,
      controller: _formula,
      focusNode: _formulaFocus,
      style: TextStyle(color: _colors.textPrimary, fontSize: 15),
      cursorColor: _accent,
      textAlignVertical: expanded ? TextAlignVertical.top : TextAlignVertical.center,
      minLines: expanded ? 3 : 1,
      maxLines: expanded ? 8 : 1,
      // Several lines take the keyboard's Enter as a line break; keep it
      // putting the value in, as on one line.
      inputFormatters: expanded ? [_EnterCommits(_commit)] : null,
      // The keyboard's Enter key (not Next) puts the value in and goes
      // down, keeping the keyboard up as Excel does.
      textInputAction: TextInputAction.newline,
      onChanged: (_) => setState(() {}),
      onEditingComplete: () {},
      onSubmitted: (_) => _commit(),
      decoration: InputDecoration.collapsed(
        hintText: 'Type a value or =formula',
        hintStyle: TextStyle(color: _colors.textTertiary),
      ),
    );
    final row = Row(
      children: [
        InkWell(
          onTap: _goTo,
          child: Container(
            width: compact ? 56 : 76,
            alignment: Alignment.center,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: _colors.textPrimary, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        Container(width: 1, height: 28, color: _colors.divider),
        // "fx" opens the formula bar to several lines, and closes it.
        Tooltip(
          message: expanded ? 'Collapse formula bar' : 'Expand formula bar',
          child: Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              onTap: () => setState(() => _formulaExpanded = !expanded),
              child: Container(
                constraints: const BoxConstraints(minWidth: 48),
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (!compact) Text('fx', style: TextStyle(color: _colors.textTertiary, fontStyle: FontStyle.italic)),
                    Icon(
                      expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 16,
                      color: _colors.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // On one line the field fills the bar's height, its tap target.
        Expanded(child: expanded ? const SizedBox.shrink() : field),
        if (_editing) ...[
          if (expanded)
            IconButton(
              tooltip: 'New line in cell',
              icon: const Icon(Icons.subdirectory_arrow_left_rounded),
              onPressed: _insertLineBreak,
            ),
          IconButton(
            tooltip: 'Cancel',
            icon: const Icon(Icons.close_rounded),
            onPressed: _cancelEditing,
          ),
          IconButton(
            tooltip: 'Next column',
            icon: const Icon(Icons.keyboard_tab_rounded),
            onPressed: () => _commit(right: true),
          ),
          IconButton(
            tooltip: 'Enter',
            icon: const Icon(Icons.check_rounded, color: _accent),
            onPressed: () => _commit(move: false),
          ),
        ],
      ],
    );
    return Material(
      color: _colors.cardBackground,
      elevation: 1,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(height: 48, child: row),
          // Opened: the text gets the bar's whole width, on several lines.
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              // Leave a row below the field for the caret's scroll padding.
              // Otherwise the keyboard can push Enter behind the app bar.
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.max(48, space.maxHeight - 48 - 12 - 48)),
                child: field,
              ),
            ),
        ],
      ),
    );
  }

  /// Put a line break into the cell's text at the cursor (Alt+Enter in
  /// Excel); the keyboard's Enter key puts the value in instead.
  void _insertLineBreak() {
    final value = _formula.value;
    final sel = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(sel.start, sel.end, '\n');
    _formula.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: sel.start + 1),
    );
    _formulaFocus.requestFocus();
    setState(() {});
  }

  Iterable<SheetName> get _namedLambdas => (_info?.names ?? const <SheetName>[])
      .where((n) => (n.sheet == null || n.sheet == _sheet) && isNamedFunction(n));

  Future<void> _namedFunctions() async {
    _commit(move: false);
    final info = _info;
    if (info == null || _busy || _saving) return;
    final names = _namedLambdas.toList();
    final id = await _menu<int>('Named functions', [
      (-1, Icons.add, 'New function'),
      for (final (i, name) in names.indexed)
        (i, Icons.functions, '${name.name} · ${name.sheet == null ? "Workbook" : info.sheets[_sheet].name}'),
    ]);
    if (!mounted || id == null) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => NamedFunctionDialog(
        book: info, sheet: _sheet, existing: id < 0 ? null : names[id], save: _applyAsync,
      ),
    );
  }

  Widget _buildFunctionHints() {
    final typed = _typedFunction!.toUpperCase();
    final matches = {
      for (final n in _namedLambdas) n.name,
      ..._functions,
    }.where((f) => f.toUpperCase().startsWith(typed)).take(30).toList();
    if (matches.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 44,
      color: _colors.cardBackground,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (final f in matches)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: ActionChip(label: Text(f), onPressed: () => _insertFunction(f)),
            ),
        ],
      ),
    );
  }

  List<Map<String, dynamic>>? _formatChart(int index, Map<String, Object?> changes) {
    if (!_apply({'op': 'formatChart', 'sheet': _sheet, 'index': index, ...changes})) return null;
    return _data?.charts;
  }

  Widget _buildToolbar() {
    final s = _activeStyle;
    Widget toggle(IconData icon, String tip, bool on, VoidCallback onTap) => IconButton(
      tooltip: tip,
      isSelected: on,
      icon: Icon(icon),
      selectedIcon: Icon(icon, color: _accent),
      style: on ? IconButton.styleFrom(backgroundColor: _accent.withValues(alpha: 0.12)) : null,
      onPressed: onTap,
    );
    Widget button(IconData icon, String tip, VoidCallback onTap) =>
        IconButton(tooltip: tip, icon: Icon(icon), onPressed: onTap);
    return Material(
      color: _colors.cardBackground,
      elevation: 3,
      child: SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            if (_data!.charts.isNotEmpty)
              button(Icons.bar_chart_rounded, 'View charts', () {
                // Read chart sources again after cell edits or recalculation.
                final charts = _data!.book.layout(_data!.sheet).charts;
                if (charts.isEmpty) return;
                showDialog<void>(
                  context: context,
                  builder: (_) => Dialog(
                    insetPadding: const EdgeInsets.all(16),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: ChartGallery(charts, dismissible: true, onEdit: _formatChart),
                    ),
                  ),
                );
              }),
            button(Icons.functions_rounded, 'AutoSum', _autoSum),
            toggle(Icons.format_bold_rounded, 'Bold', s?.bold ?? false, () => _format({'bold': !(s?.bold ?? false)})),
            toggle(Icons.format_italic_rounded, 'Italic', s?.italic ?? false, () => _format({'italic': !(s?.italic ?? false)})),
            toggle(
              Icons.format_underlined_rounded,
              'Underline',
              (s?.underline ?? 'none') != 'none',
              () => _format({'underline': (s?.underline ?? 'none') != 'none' ? 'none' : 'single'}),
            ),
            button(Icons.format_color_fill_rounded, 'Fill colour', () => _pickColor(fill: true)),
            button(Icons.format_color_text_rounded, 'Text colour', () => _pickColor(fill: false)),
            button(Icons.format_align_left_rounded, 'Alignment', _pickAlignment),
            button(Icons.onetwothree_rounded, 'Number format', _pickNumberFormat),
            button(Icons.border_all_rounded, 'Borders', _pickBorders),
            button(Icons.call_merge_rounded, 'Merge cells', _toggleMerge),
            button(Icons.table_rows_rounded, 'Rows and columns', _insertDelete),
            button(Icons.arrow_downward_rounded, 'Sort A to Z', () => _sort(true)),
            button(Icons.arrow_upward_rounded, 'Sort Z to A', () => _sort(false)),
            button(Icons.ac_unit_rounded, 'Freeze', _freeze),
            button(Icons.content_copy_rounded, 'Copy', _copy),
            button(Icons.content_paste_rounded, 'Paste', _paste),
            button(Icons.backspace_outlined, 'Clear', _clear),
          ],
        ),
      ),
    );
  }

  Widget _buildTabs() {
    final info = _info!;
    return Material(
      color: _colors.background,
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            IconButton(
              tooltip: 'Add sheet',
              icon: const Icon(Icons.add_rounded),
              onPressed: _saving || _busy ? null : () async {
                if (!await _ensureWorkbook() || !mounted) return;
                _apply({'op': 'addSheet', 'name': null, 'at': null});
                setState(() {});
              },
            ),
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = 0; i < info.sheets.length; i++)
                    if (info.sheets[i].visible)
                      GestureDetector(
                        onTap: () => _switchSheet(i),
                        onLongPress: () => _sheetMenu(i),
                        child: Container(
                          margin: const EdgeInsets.only(right: 2, top: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: i == _sheet ? _colors.cardBackground : Colors.transparent,
                            border: Border(
                              bottom: BorderSide(color: i == _sheet ? _accent : Colors.transparent, width: 3),
                            ),
                          ),
                          child: Text(
                            info.sheets[i].name,
                            style: TextStyle(
                              color: i == _sheet ? _accent : _colors.textSecondary,
                              fontWeight: i == _sheet ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFindBar() {
    final count = _found.isEmpty
        ? (_findController.text.isEmpty ? '' : 'No matches')
        : '${_foundIndex + 1} of ${_found.length}';
    InputDecoration field(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    );
    return Material(
      color: _colors.cardBackground,
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _findController,
                    autofocus: true,
                    decoration: field('Find'),
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _runFind(),
                  ),
                ),
                if (count.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(count, style: TextStyle(color: _colors.textTertiary, fontSize: 12)),
                  ),
                IconButton(icon: const Icon(Icons.search_rounded), onPressed: _runFind),
                IconButton(icon: const Icon(Icons.keyboard_arrow_up_rounded), onPressed: () => _stepFound(-1)),
                IconButton(icon: const Icon(Icons.keyboard_arrow_down_rounded), onPressed: () => _stepFound(1)),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() => _findOpen = false),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(child: TextField(controller: _replaceController, decoration: field('Replace with'))),
                TextButton(onPressed: _replaceAll, child: const Text('Replace all')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
