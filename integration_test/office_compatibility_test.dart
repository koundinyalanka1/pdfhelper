// Run against packaged libraries. Each case owns its files and needs no
// storage permission, cloud account or sample documents on the device.
import 'dart:io';

import 'package:flutter_pdf_core/flutter_pdf_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import '../test/support/chart_fixtures.dart';
import '../test/support/legacy_excel_fixture.dart';
import '../test/support/store_zip.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  void workflow(String name, Future<void> Function(Directory) check) {
    testWidgets(name, (tester) async {
      await tester.runAsync(() async {
        final root = await (await getTemporaryDirectory()).createTemp(
          'office_',
        );
        try {
          await check(root);
        } finally {
          await root.delete(recursive: true);
        }
      });
    });
  }

  workflow('Excel 4 conversion, recalculation and a second save', (root) async {
    final original = legacyExcelWorksheet();
    final source = File('${root.path}/Résumé 1993.xls');
    await source.writeAsBytes(original, flush: true);
    final path = '${root.path}/Résumé 1993.xlsx';
    final legacy = await SheetCore.open(source.path);
    try {
      expect(legacy.info().writesBack, isFalse);
      await legacy.save(path, SheetFormat.xlsx);
    } finally {
      legacy.close();
    }
    final copy = await SheetCore.open(path);
    try {
      expect(copy.cell(0, 0, 1).text, '10');
      copy.setCell(0, 0, 0, '12');
      expect(copy.cell(0, 0, 1).text, '24');
      await copy.save(path, SheetFormat.xlsx);
    } finally {
      copy.close();
    }
    final saved = await SheetCore.open(path);
    try {
      expect(saved.cell(0, 0, 1).formula, isTrue);
      expect(saved.cell(0, 0, 1).text, '24');
      expect(saved.cell(0, 1, 0).text, '1904-01-02');
      expect(await source.readAsBytes(), original);
    } finally {
      saved.close();
    }
  });

  workflow('named functions update the chart after undo and reopen', (
    root,
  ) async {
    final file = File('${root.path}/Budget 预算.xlsx');
    await file.writeAsBytes(storeZip(chartWorkbook()));
    final book = await SheetCore.open(file.path);
    try {
      await book.applyAsync({
        'op': 'defineName',
        'name': 'Square',
        'sheet': null,
        'refersTo': '=LAMBDA(x,x*x)',
      });
      book.setCell(0, 0, 1, '4');
      book.setCell(0, 0, 0, '=Square(B1)');
      book.setCell(0, 0, 2, '=MAP(SEQUENCE(3),Square)');
      expect(book.cell(0, 2, 2).text, '9');
      book.setCell(0, 0, 1, '5');
      expect(book.layout(1).charts.single['series'][0]['values'], [25, -9]);
      await book.undoAsync();
      expect(book.layout(0).charts.single['series'][0]['values'], [16, -9]);
      await book.redoAsync();
      await book.save(file.path, SheetFormat.xlsx);
    } finally {
      book.close();
    }
    final saved = await SheetCore.open(file.path);
    try {
      await saved.recalculateAsync();
      expect(saved.cell(0, 2, 2).text, '9');
      expect(saved.layout(1).charts.single['series'][0]['values'], [25, -9]);
      saved.setCell(0, 0, 1, '6');
      expect(saved.cell(0, 0, 0).text, '36');
      expect(saved.layout(0).charts.single['series'][0]['values'], [36, -9]);
    } finally {
      saved.close();
    }
  });

  workflow('PowerPoint chart edits retain builds and export two PDF pages', (
    root,
  ) async {
    final file = File('${root.path}/May & June.pptx');
    await file.writeAsBytes(storeZip(chartDeck()));
    final deck = await SlideCore.open(file.path);
    try {
      deck.apply({
        'op': 'formatChart',
        'slide': 0,
        'shape': 7,
        'title': 'Plan & actual',
        'colors': [
          [0, 0x2868c7],
        ],
        'names': [
          [0, 'May <June>'],
        ],
      });
      await deck.save(file.path);
    } finally {
      deck.close();
    }
    final saved = await SlideCore.open(file.path);
    final pdf = '${root.path}/May & June.pdf';
    try {
      final scene = saved.scene(0);
      expect(scene.items.single.chart!['title'], 'Plan & actual');
      expect(scene.items.single.chart!['series'][0]['color'], 0x2868c7);
      expect(scene.items.single.chart!['series'][0]['name'], 'May <June>');
      expect(scene.effects.first.kind, 'fade');
      expect(scene.effects.first.duration, 400);
      expect(scene.effects.last.exit, isTrue);
      expect(await saved.exportPdf(pdf), 2);
    } finally {
      saved.close();
    }
    expect(await PdfCore.pageCountAsync(pdf), 2);
    final page = await PdfCore.renderPageRgbaAsync(
      pdf,
      0,
      width: 240,
      height: 180,
    );
    expect(page.width, 240);
    expect(page.height, 180);
  });
}
