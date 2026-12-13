import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/sheet_editor_screen.dart';
import 'package:pdfhelper/services/document_save_service.dart';
import 'package:pdfhelper/services/draft_service.dart';
import 'package:pdfhelper/services/editor_draft.dart';
import 'package:pdfhelper/services/recent_files_service.dart';
import 'package:pdfhelper/widgets/sheet/sheet_grid.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chart_fixtures.dart';
import '../support/fake_path_provider.dart';
import '../support/legacy_excel_fixture.dart';
import '../support/store_zip.dart';

/// The spreadsheet screen, driven through the real spreadsheet engine:
///   eval "$(bash scripts/build_libs.sh env)"
///   flutter test test/screens/sheet_editor_screen_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_sheet_editor');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    // A save records the file in Recent; a record left waiting by an
    // earlier test would hold this test's saves up behind it.
    RecentFilesService.resetCacheForTesting();
    DocumentSaveService.publishOverride = false;
    EditorDraft.serviceOverride = DraftService(
      directory: Directory('${root.path}/Drafts'),
    );
  });

  tearDown(() {
    EditorDraft.serviceOverride = null;
    DocumentSaveService.publishOverride = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  Widget app(Widget home) => ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    child: MaterialApp(home: home),
  );

  Future<void> flush(WidgetTester tester, {int rounds = 12}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Flushes until [finder] finds something: for steps that wait on the
  /// engine and the file system, which take longer on a busy machine.
  Future<void> until(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
  }) async {
    for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
      await flush(tester, rounds: 1);
    }
  }

  final available = SheetCore.isAvailable;

  String formulaText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField).first).controller!.text;

  /// Tap a cell at 100% zoom with default sizes (64 by 20 pixels).
  Future<void> tapCell(WidgetTester tester, int row, int col) async {
    final origin = tester.getTopLeft(find.byType(SheetGrid));
    await tester.tapAt(
      origin +
          Offset(
            SheetGrid.headerWidth + col * 64 + 30,
            SheetGrid.headerHeight + row * 20 + 10,
          ),
    );
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<String> makeBook() async {
    final path = '${root.path}/accounts.xlsx';
    final book = SheetCore.create();
    book.setCell(0, 0, 0, '10');
    book.setCell(0, 1, 0, '20');
    book.setCell(0, 2, 0, '=SUM(A1:A2)');
    await saveBook(book, path);
    book.close();
    return path;
  }

  testWidgets('view chart data on a worksheet and a separate chart tab', (tester) async {
    final file = File('${root.path}/sales.xlsx')..writeAsBytesSync(storeZip(chartWorkbook()));
    await tester.pumpWidget(app(SheetEditorScreen(path: file.path)));
    await until(tester, find.byTooltip('View charts'));
    await tester.tap(find.byTooltip('View charts'));
    await tester.pumpAndSettle();
    expect(find.text('Expenses'), findsOneWidget);
    await tester.tap(find.byTooltip('Show chart values'));
    await tester.pump();
    expect(find.text('12.0'), findsOneWidget);
    await tester.tap(find.byTooltip('Edit chart'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Chart title'), 'Household costs');
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Series 1 name'), 'Actual spending');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Household costs'), findsOneWidget);
    expect(find.text('Actual spending'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Graph'));
    await flush(tester);
    expect(find.text('Household costs'), findsOneWidget);
    await tester.tap(find.byTooltip('Undo'));
    await until(tester, find.text('Expenses'));
    expect(find.text('Expenses'), findsOneWidget);
    await tester.tap(find.byTooltip('Redo'));
    await until(tester, find.text('Household costs'));
    expect(find.text('Household costs'), findsOneWidget);
    expect(find.byType(SheetGrid), findsNothing);
    await tester.tap(find.text('Sales'));
    await flush(tester);
    expect(find.byType(SheetGrid), findsOneWidget);
  }, skip: !available);

  void useSmallPhone(WidgetTester tester) {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1280);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  testWidgets('a swipe still pans the grid without moving the formula bar', (
    tester,
  ) async {
    useSmallPhone(tester);
    final path = (await tester.runAsync(makeBook))!;
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    final grid = find.byType(SheetGrid);
    await until(tester, grid);
    final controller = tester.widget<SheetGrid>(grid).controller;
    final formula = find.byTooltip('Expand formula bar');
    final before = tester.getTopLeft(formula);
    final finger = await tester.startGesture(tester.getCenter(grid));
    await finger.moveBy(const Offset(0, -40));
    await tester.pump();
    await finger.moveBy(const Offset(0, -90));
    await finger.up();
    await tester.pumpAndSettle();
    expect(controller.scrollY, greaterThan(0));
    expect(tester.getTopLeft(formula), before);
    expect(find.byTooltip('Add sheet').hitTestable(), findsOneWidget);
  }, skip: !available);

  testWidgets('chart edits survive the keyboard and rotation on a small phone', (
    tester,
  ) async {
    useSmallPhone(tester);

    final file = File('${root.path}/Budget.xlsx')
      ..writeAsBytesSync(storeZip(chartWorkbook()));
    await tester.pumpWidget(app(SheetEditorScreen(path: file.path)));
    await until(tester, find.byTooltip('View charts'));
    await tester.tap(find.byTooltip('View charts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit chart'));
    await tester.pumpAndSettle();
    final title = find.widgetWithText(TextField, 'Chart title');
    await tester.ensureVisible(title);
    await tester.enterText(title, 'Daily costs');
    tester.view.viewInsets = const FakeViewPadding(bottom: 560);
    await tester.pumpAndSettle();
    expect(find.text('Apply').hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(1280, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.text('Apply').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Apply'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('Daily costs'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Graph'));
    await until(tester, find.text('Daily costs'));
    expect(find.text('Daily costs'), findsOneWidget);
  }, skip: !available);

  testWidgets('a multiline formula stays editable above the phone keyboard', (
    tester,
  ) async {
    useSmallPhone(tester);

    final path = (await tester.runAsync(makeBook))!;
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await until(tester, find.byTooltip('Expand formula bar'));
    await tester.tap(find.byTooltip('Expand formula bar'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField).first;
    await tester.enterText(field, '=SUM(\n1,\n2,\n3,\n9\n)');
    tester.view.viewInsets = const FakeViewPadding(bottom: 640);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Enter').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Enter'));
    tester.view.resetViewInsets();
    await until(tester, find.text('XLSX · Edited'));
    await tester.tap(find.text('Save'));
    await until(tester, find.text('XLSX'));
    final saved = (await tester.runAsync(() => SheetCore.open(path)))!;
    try {
      expect(saved.cell(0, 0, 0).formula, isTrue);
      expect(saved.cell(0, 0, 0).text, '15');
    } finally {
      saved.close();
    }
  }, skip: !available);

  testWidgets('Excel 4 saves an editable XLSX and keeps the original worksheet', (tester) async {
    final source = File('${root.path}/Estimate.xls');
    final original = legacyExcelWorksheet();
    source.writeAsBytesSync(original);
    await tester.pumpWidget(app(SheetEditorScreen(path: source.path)));
    await until(tester, find.text('XLS'));
    expect(find.text('XLS'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await until(tester, find.text('XLSX'));
    expect(find.text('XLSX'), findsOneWidget);
    final path = '${root.path}/documents/Edited/Estimate.xlsx';
    final copy = (await tester.runAsync(() => SheetCore.open(path)))!;
    try {
      expect(copy.cell(0, 0, 1).formula, isTrue);
      expect(copy.cell(0, 0, 1).text, '10');
      expect(copy.cell(0, 1, 0).text, '1904-01-02');
      copy.setCell(0, 0, 0, '12');
      expect(copy.cell(0, 0, 1).text, '24');
      expect(source.readAsBytesSync(), original);
    } finally {
      copy.close();
    }
  }, skip: !available);

  testWidgets('Calc saves a separate copy with live formulas and typed dates', (tester) async {
    final source = File('${root.path}/Shift.sxc');
    final original = storeZip({'content.xml':
      '<office:document-content xmlns:office="http://openoffice.org/2000/office" xmlns:table="http://openoffice.org/2000/table">'
      '<office:body><table:table table:name="Time"><table:table-row>'
      '<table:table-cell table:value-type="float" table:value="5"/>'
      '<table:table-cell table:formula="oooc:=[.A1]*3"/>'
      '<table:table-cell table:value-type="date" table:date-value="2024-02-29"/>'
      '</table:table-row></table:table></office:body></office:document-content>'});
    source.writeAsBytesSync(original);
    await tester.pumpWidget(app(SheetEditorScreen(path: source.path)));
    await until(tester, find.text('SXC'));
    expect(find.text('SXC'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await until(tester, find.text('XLSX'));
    expect(find.text('XLSX'), findsOneWidget);
    final path = '${root.path}/documents/Edited/Shift.xlsx';
    final copy = (await tester.runAsync(() => SheetCore.open(path)))!;
    try {
      expect(copy.cell(0, 0, 1).text, '15');
      expect(copy.cell(0, 0, 2).text, '2024-02-29');
      copy.setCell(0, 0, 0, '7');
      expect(copy.cell(0, 0, 1).text, '21');
      expect(source.readAsBytesSync(), original);
    } finally {
      copy.close();
    }
  }, skip: !available);

  testWidgets('Numbers can save an XLSX without editing the original', (
    tester,
  ) async {
    final file = File('${root.path}/Budget.numbers');
    final before = storeZip({
      'index.xml': '<document><workspace-array><workspace workspace-name="Trip">'
          '<page-info><tabular-model name="Flights"><grid numrows="2" numcols="2">'
          '<datasource><t ct="0"><ct s="Cost"/></t><n ct="257" v="123"/></datasource>'
          '</grid></tabular-model></page-info></workspace></workspace-array></document>',
    });
    file.writeAsBytesSync(before);
    await tester.pumpWidget(app(SheetEditorScreen(path: file.path)));
    await until(tester, find.text('NUMBERS'));
    await tester.tap(find.byTooltip('More'));
    await flush(tester);
    expect(find.text('Browse original package'), findsOneWidget);
    await tester.tap(find.text('Import details'));
    await flush(tester);
    expect(find.text('Numbers import'), findsOneWidget);
    await tester.tap(find.text('Save XLSX copy'));
    await until(tester, find.text('XLSX'));
    final path = '${root.path}/documents/Edited/Budget.xlsx';
    final copy = await tester.runAsync(() => SheetCore.open(path));
    expect(copy!.info().sheets.single.name, 'Trip - Flights');
    expect(copy.cell(0, 1, 1).text, '123');
    copy.close();
    expect(file.readAsBytesSync(), before);
  }, skip: !available);

  testWidgets('says why when the file cannot be opened', (tester) async {
    await tester.pumpWidget(
      app(SheetEditorScreen(path: '${root.path}/missing.xlsx')),
    );
    await flush(tester);
    expect(find.text('Could not open missing.xlsx'), findsOneWidget);
  }, skip: !available);

  for (final ext in ['csv', 'tsv']) {
    testWidgets('adding a sheet preserves the original $ext and switches to XLSX', (tester) async {
      final source = File('${root.path}/accounts.$ext');
      final input = 'id,name\n1,Anne\n'.replaceAll(',', ext == 'csv' ? ',' : '\t');
      source.writeAsStringSync(input);
      await tester.pumpWidget(app(SheetEditorScreen(path: source.path)));
      await until(tester, find.byTooltip('Add sheet'));
      for (final choice in ['Cancel', 'Create copy']) {
        await tester.tap(find.byTooltip('Add sheet'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(choice));
        await flush(tester);
        expect(source.readAsStringSync(), input);
      }
      await until(tester, find.text('XLSX · Edited'));
      await tester.tap(find.text('Save'));
      await flush(tester);
      expect(source.readAsStringSync(), input);
      await tester.runAsync(() async {
        final file = root.listSync(recursive: true).whereType<File>()
            .singleWhere((f) => f.uri.path.endsWith('/Edited/accounts.xlsx'));
        final book = await SheetCore.open(file.path);
        expect(book.info().sheets.length, 2);
        expect(book.cell(0, 1, 1).text, 'Anne');
        book.close();
      });
    }, skip: !available);
  }

  testWidgets('named function suggestions, scope, edits and save', (tester) async {
    final path = (await tester.runAsync(makeBook))!;
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);
    Future<void> choose(String item) async {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Named functions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }
    await choose('New function');
    await tester.enterText(find.byType(TextFormField).first, 'ProductTo');
    const body = '=LAMBDA(x,IF(x<=1,1,x*ProductTo(x-1)))';
    await tester.enterText(find.byType(TextFormField).last, body);
    await tester.tap(find.text('Apply'));
    await flush(tester);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '=prod');
    await tester.pump();
    await tester.tap(find.text('ProductTo'));
    await tester.pump();
    expect(formulaText(tester), '=ProductTo(');
    await tester.enterText(find.byType(TextField).first, '=ProductTo(4)');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    await choose('ProductTo · Workbook');
    await tester.enterText(find.byType(TextFormField).last, '=LAMBDA(x,x+7)');
    await tester.tap(find.text('Apply'));
    await flush(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Undo'));
    await flush(tester);
    await tester.tap(find.text('Save'));
    await flush(tester);
    final copy = (await tester.runAsync(() => SheetCore.open(path)))!;
    expect(copy.cell(0, 0, 0).text, '24');
    expect(copy.info().names.single.name, 'ProductTo');
    copy.setCell(0,0,0,'=ProductTo(5)');
    expect(copy.cell(0,0,0).text, '120');
    copy.close();
    await choose('ProductTo · Workbook');
    expect(tester.widget<TextField>(find.descendant(of:find.byType(TextFormField).last,
      matching:find.byType(TextField))).controller!.text.toUpperCase(),body.toUpperCase());
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  }, skip: !available);

  testWidgets('editing an array anchor updates the spill range and its total', (tester) async {
    final path = '${root.path}/sequence.xlsx';
    await tester.runAsync(() async {
      final book = SheetCore.create();
      book.setCell(0, 0, 0, '=SEQUENCE(2)');
      book.setCell(0, 0, 1, '=SUM(A1#)');
      await saveBook(book, path);
      book.close();
    });
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '=MAP(SEQUENCE(3),LAMBDA(x,x*x))');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    if (find.byTooltip('Cancel').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pump();
    }
    await tapCell(tester, 2, 0);
    expect(formulaText(tester), '9');
    await tester.tap(find.text('Save'));
    await flush(tester);
    final copy = (await tester.runAsync(() => SheetCore.open(path)))!;
    expect(copy.cell(0, 0, 1).text, '14');
    copy.close();
  }, skip: !available);

  testWidgets('types into a cell, recalculates and saves', (tester) async {
    late String path;
    await tester.runAsync(() async => path = await makeBook());
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    expect(find.text('A1'), findsOneWidget);
    expect(formulaText(tester), '10');
    await tapCell(tester, 2, 0);
    expect(find.text('A3'), findsOneWidget);
    expect(formulaText(tester), '=SUM(A1:A2)');

    await tapCell(tester, 0, 0);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '15');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    // Enter moved down to A2, ready to type.
    expect(find.text('A2'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    expect(find.text('XLSX · Edited'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await flush(tester);
    expect(find.text('XLSX'), findsOneWidget);

    late String total;
    await tester.runAsync(() async {
      final book = await SheetCore.open(path);
      total = book.cell(0, 2, 0).text;
      book.close();
    });
    expect(total, '35');
  }, skip: !available);

  testWidgets('undo and redo run off the screen and restore the cell', (
    tester,
  ) async {
    late String path;
    await tester.runAsync(() async => path = await makeBook());
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '99');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    await tapCell(tester, 0, 0);
    expect(formulaText(tester), '99');

    Future<void> waitFor(String text) async {
      for (var i = 0; i < 100 && formulaText(tester) != text; i++) {
        await flush(tester, rounds: 1);
      }
    }

    await tester.tap(find.byTooltip('Undo'));
    await waitFor('10');
    expect(formulaText(tester), '10');
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await tester.tap(find.byTooltip('Redo'));
    await waitFor('99');
    expect(formulaText(tester), '99');
  }, skip: !available);

  testWidgets('unsaved changes are kept and offered back on reopening', (
    tester,
  ) async {
    late String path;
    await tester.runAsync(() async => path = await makeBook());
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '42');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    // Editing pauses: the recovery copy is written.
    await tester.pump(const Duration(seconds: 4));
    await flush(tester, rounds: 30);

    // The app goes away without saving.
    await tester.pumpWidget(const SizedBox());
    await flush(tester, rounds: 4);

    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await until(tester, find.text('Restore unsaved changes?'));
    expect(find.text('Restore unsaved changes?'), findsOneWidget);
    await tester.tap(find.text('Restore'));
    await until(tester, find.text('XLSX · Edited'));
    expect(formulaText(tester), '42');
    expect(find.text('XLSX · Edited'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await until(tester, find.text('XLSX'));
    late String saved;
    await tester.runAsync(() async {
      final book = await SheetCore.open(path);
      saved = book.cell(0, 0, 0).text;
      book.close();
    });
    expect(saved, '42');

    // Saved: nothing is offered next time.
    await tester.pumpWidget(const SizedBox());
    await flush(tester, rounds: 4);
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester, rounds: 20);
    expect(find.text('Restore unsaved changes?'), findsNothing);
    expect(formulaText(tester), '42');
  }, skip: !available);

  testWidgets('a column heading border drags wider; the resize sheet steps it', (
    tester,
  ) async {
    late String path;
    await tester.runAsync(() async => path = await makeBook());
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    // Column A's border in the heading, dragged 60 pixels right.
    final origin = tester.getTopLeft(find.byType(SheetGrid));
    await tester.timedDragFrom(
      origin + const Offset(SheetGrid.headerWidth + 64, SheetGrid.headerHeight / 2),
      const Offset(60, 0),
      const Duration(milliseconds: 300),
    );
    await flush(tester, rounds: 4);
    expect(find.text('XLSX · Edited'), findsOneWidget);
    // Where B1 was is now inside the wider A1.
    await tester.tapAt(origin + const Offset(SheetGrid.headerWidth + 100, SheetGrid.headerHeight + 10));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('A1'), findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Rows and columns'));
    await tester.tap(find.byTooltip('Rows and columns'));
    await flush(tester, rounds: 4);
    final resize = find.text('Make wider, narrower, taller or shorter');
    await tester.ensureVisible(resize);
    await tester.pump();
    await tester.tap(resize);
    await flush(tester, rounds: 4);
    // The sheet slides up.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Column A width'), findsOneWidget);
    expect(find.text('17 characters'), findsOneWidget);
    await tester.tap(find.byTooltip('Narrower'));
    await tester.pump();
    expect(find.text('15 characters'), findsOneWidget);
    await tester.tap(find.byTooltip('Taller'));
    await tester.pump();
    expect(find.text('20 points'), findsOneWidget);
    await tester.tap(find.byTooltip('Default width'));
    await tester.pump();
    expect(find.text('8.43 characters'), findsOneWidget);
  }, skip: !available);

  testWidgets('the formula bar expands to several lines and Enter still puts the value in', (
    tester,
  ) async {
    late String path;
    await tester.runAsync(() async => path = await makeBook());
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    TextField field() => tester.widget<TextField>(find.byType(TextField).first);
    expect(field().maxLines, 1);
    await tester.tap(find.byTooltip('Expand formula bar'));
    await tester.pump();
    expect(field().maxLines, 8);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'line one');
    await tester.tap(find.byTooltip('New line in cell'));
    await tester.pump();
    expect(formulaText(tester), 'line one\n');
    await tester.enterText(find.byType(TextField).first, 'line one\nline two');
    // The keyboard's Enter arrives as a typed line break.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'line one\nline two\n',
        selection: TextSelection.collapsed(offset: 18),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('A2'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    await tapCell(tester, 0, 0);
    expect(formulaText(tester), 'line one\nline two');

    await tester.tap(find.byTooltip('Collapse formula bar'));
    await tester.pump();
    expect(field().maxLines, 1);
  }, skip: !available);

  testWidgets('a new spreadsheet is written by its first save', (
    tester,
  ) async {
    final path = '${root.path}/new.xlsx';
    await tester.pumpWidget(app(SheetEditorScreen(path: path, isNew: true)));
    await flush(tester);
    expect(File(path).existsSync(), isFalse);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Name');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    for (var i = 0; i < 100 && !File(path).existsSync(); i++) {
      await flush(tester, rounds: 1);
    }
    expect(File(path).existsSync(), isTrue);
  }, skip: !available);

  testWidgets('convert SYLK to XLSX without editing the source', (
    tester,
  ) async {
    const source = 'ID;P\nC;X1;Y1;K42\nE\n';
    final file = File('${root.path}/Totals.slk')..writeAsStringSync(source);
    await tester.pumpWidget(app(SheetEditorScreen(path: file.path)));
    await until(tester, find.byType(SheetGrid));
    await tester.tap(find.text('Save'));
    await tester.pump();
    await until(tester, find.text('Totals.xlsx'));
    final saved = File('${root.path}/documents/Edited/Totals.xlsx');
    expect(saved.existsSync(), isTrue);
    await tester.runAsync(() async {
      final book = await SheetCore.open(saved.path);
      expect(book.cell(0, 0, 0).text, '42');
      book.close();
    });
    expect(file.readAsStringSync(), source);
  }, skip: !available);

  testWidgets('a flat OpenDocument spreadsheet is saved as a new .ods', (
    tester,
  ) async {
    final path = '${root.path}/bills.fods';
    File(path).writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<office:document '
      'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
      'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
      'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
      'office:version="1.3" '
      'office:mimetype="application/vnd.oasis.opendocument.spreadsheet">'
      '<office:body><office:spreadsheet><table:table table:name="Bills">'
      '<table:table-row><table:table-cell office:value-type="float" '
      'office:value="12"><text:p>12</text:p></table:table-cell>'
      '</table:table-row></table:table></office:spreadsheet></office:body>'
      '</office:document>\n',
    );
    final original = File(path).readAsBytesSync();
    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('Bills'), findsOneWidget);
    expect(
      find.textContaining(
        'It will be saved as an OpenDocument spreadsheet (.ods).',
      ),
      findsOneWidget,
    );

    await tapCell(tester, 0, 1);
    expect(find.text('B1'), findsOneWidget);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '=A1*2');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    expect(find.text('FODS · Edited'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    // The button shows again once the save has finished.
    await until(tester, find.text('Save'));
    expect(find.text('ODS'), findsOneWidget);

    final edited = Directory('${root.path}/documents/Edited');
    final saved = File('${edited.path}/bills.ods');
    expect(
      saved.existsSync(),
      isTrue,
      reason: Directory(root.path).listSync(recursive: true).join('\n'),
    );
    late String doubled;
    late WorkbookInfo info;
    await tester.runAsync(() async {
      final book = await SheetCore.open(saved.path);
      doubled = book.cell(0, 0, 1).text;
      info = book.info();
      book.close();
    });
    expect(doubled, '24');
    expect(info.format, SheetFormat.ods);
    expect(info.writesBack, isTrue);
    // The flat original is left exactly as it was.
    expect(File(path).readAsBytesSync(), original);

    // A second save goes to the same copy.
    await tapCell(tester, 0, 2);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'paid');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await until(tester, find.text('Save'));
    expect(
      edited.listSync().map((e) => e.uri.pathSegments.last).toList(),
      ['bills.ods'],
    );
    late String note;
    await tester.runAsync(() async {
      final book = await SheetCore.open(saved.path);
      note = book.cell(0, 0, 2).text;
      book.close();
    });
    expect(note, 'paid');
    expect(File(path).readAsBytesSync(), original);
  }, skip: !available);

  testWidgets('an HTML Excel report saved as .xls opens, edits and saves as .xlsx', (
    tester,
  ) async {
    final rows = StringBuffer()
      ..write(
        '<html xmlns:o="urn:schemas-microsoft-com:office:office" '
        'xmlns:x="urn:schemas-microsoft-com:office:excel">'
        '<head><meta charset="UTF-8"></head><body><table>'
        '<tr><td colspan="4" style="font-weight:bold;font-size:14px">'
        'QR Code Placing Pendency Data - Mandal Level Office</td></tr>'
        '<tr><th style="background:#103d89;color:#fff;border:1px solid #999">S.No</th>'
        '<th style="background:#103d89;color:#fff;border:1px solid #999">Department Name</th>'
        '<th style="background:#103d89;color:#fff;border:1px solid #999">Location Level Name</th>'
        '<th style="background:#103d89;color:#fff;border:1px solid #999">OrgUnit Name</th></tr>',
      );
    for (var i = 1; i <= 86; i++) {
      rows.write(
        '<tr><td style="border:1px solid #ccc">$i</td>'
        '<td style="border:1px solid #ccc">Intermediate Education Department</td>'
        '<td style="border:1px solid #ccc">Mandal Level Office</td>'
        '<td style="border:1px solid #ccc">Govt Junior College $i</td></tr>',
      );
    }
    rows.write('</table></body></html>');
    final original = rows.toString();
    final path = '${root.path}/pendency.xls';
    File(path).writeAsStringSync(original);

    await tester.pumpWidget(app(SheetEditorScreen(path: path)));
    await flush(tester);

    expect(
      find.textContaining(
        'This file is an HTML spreadsheet. '
        'It will be saved as an Excel workbook (.xlsx).',
      ),
      findsOneWidget,
    );

    // Edit cell A3 (row 2, col 0) and save as a new .xlsx copy.
    await tapCell(tester, 2, 0);
    expect(find.text('A3'), findsOneWidget);
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '999');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pump();

    await tester.tap(find.text('Save'));
    await tester.pump();
    await until(tester, find.text('Save'));

    final saved = File('${root.path}/documents/Edited/pendency.xlsx');
    expect(saved.existsSync(), isTrue);
    late String title;
    late String editedCell;
    late String lastRowOrg;
    await tester.runAsync(() async {
      final book = await SheetCore.open(saved.path);
      title = book.cell(0, 0, 0).text;
      editedCell = book.cell(0, 2, 0).text;
      lastRowOrg = book.cell(0, 87, 3).text;
      book.close();
    });
    expect(title, 'QR Code Placing Pendency Data - Mandal Level Office');
    expect(editedCell, '999');
    expect(lastRowOrg, 'Govt Junior College 86');
    // The original .xls is never modified.
    expect(File(path).readAsStringSync(), original);
  }, skip: !available);
}

Future<void> saveBook(SheetBook book, String path) async {
  await book.save(path, SheetFormat.xlsx);
}
