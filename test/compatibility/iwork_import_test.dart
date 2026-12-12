import 'dart:io';

import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/models/doc_kind.dart';
import 'package:pdfhelper/services/document_router.dart';
import 'package:pdfhelper/services/export_fonts.dart';

// Table count and a known cell value, including rich text, dates, old style
// cached results and sparse rows. A sheet can contain multiple tables.
const _numbers = {
  'Numbers_2.numbers': (1, 'B2'),
  'testNumbers.numbers': (3, 'Beginning Balance'),
  'testMultipleSheets.numbers': (9, 'Sums tables!!'),
  'testNumbersCharts.numbers': (4, 'average pay'),
  'testNumbers2013.numbers': (3, 'Category'),
  'tableHeaders.numbers': (2, 'header1'),
  'test-1.numbers': (3, 'XXX_COL_1'),
  'test-2.numbers': (1, 'Transaction Details'),
  'test-4.2.3.numbers': (3, 'Styled text'),
  'test-formats.numbers': (1, 'column_1 header_1'),
  'test-empty-rows.numbers': (1, 'C_1'),
  'test-titles.numbers': (4, 'test: title, no caption'),
  'issue-102-v15.1.numbers': (1, 'Cats'),
};

const _keynote = {
  'testBulletPoints.key': (2, 'bullet point 1'),
  'testKeynote.key': (3, 'A sample presentation'),
  'testKeynote2013.key': (3, 'A sample presentation'),
  'testKeynote2018.key': (2, 'Libreoffice 6.2'),
  'testTables.key': (1, 'row 3'),
  'testTextBoxes.key': (1, 'text3'),
};

final _noBody = [
  'encrypted.numbers',
  'tableNames.numbers',
  'testMasterSlideTable.key',
  for (var i = 1; i <= 6; i++) 'Keynote_$i.key',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['DOCHELPER_IWORK_SAMPLES'];
  if (root == null || root.isEmpty) {
    test('local iWork imports', () {}, skip: 'Set DOCHELPER_IWORK_SAMPLES');
    return;
  }
  for (final name in [..._numbers.keys, ..._keynote.keys, ..._noBody]) {
    test(name, () async {
      final file = File('$root/$name');
      final bytes = await file.readAsBytes();
      addTearDown(() async => expect(await file.readAsBytes(), bytes));
      final isKeynote = name.endsWith('.key');
      expect(
        await DocumentRouter.resolveKind(file.path),
        isKeynote ? DocKind.slides : DocKind.sheet,
      );
      if (_noBody.contains(name)) {
        if (isKeynote) {
          await expectLater(
            SlideCore.open(file.path),
            throwsA(
              isA<SlideCoreException>().having(
                (e) => e.code,
                'code',
                'UNSUPPORTED',
              ),
            ),
          );
        } else {
          await expectLater(
            SheetCore.open(file.path),
            throwsA(
              isA<SheetCoreException>().having(
                (e) => e.code,
                'code',
                'UNSUPPORTED',
              ),
            ),
          );
        }
        return;
      }
      final scratch = await Directory.systemTemp.createTemp('iwork_');
      addTearDown(() => scratch.delete(recursive: true));
      final path = '${scratch.path}/copy';
      if (isKeynote) {
        final (count, expected) = _keynote[name]!;
        final deck = await SlideCore.open(file.path);
        addTearDown(deck.close);
        final info = deck.info();
        expect(info.format, 'key');
        expect(info.writesBack, isFalse);
        expect(info.slideCount, count);
        final text = deck.plainText();
        expect(text, contains(expected));
        expect(text, isNot(contains('A nice comment')));
        expect(text, isNot(contains('A nice note')));
        if (count == 3) {
          String slideText(int i) => deck
              .scene(i)
              .items
              .expand((item) => item.text?.paragraphs ?? const <String>[])
              .join(' ');
          expect(slideText(0), contains(expected));
          expect(slideText(1), contains('Slide 1'));
          expect(slideText(2), contains('Cell one'));
        }
        expect(await deck.save('$path.odp'), 'odp');
        final copy = await SlideCore.open('$path.odp');
        addTearDown(copy.close);
        expect(copy.info().slideCount, count);
        expect(copy.plainText(), text);
        expect(await copy.exportPdf('$path.pdf', hidden: true), count);
      } else {
        final (count, expected) = _numbers[name]!;
        final book = await SheetCore.open(file.path);
        addTearDown(book.close);
        final info = book.info();
        expect(info.importedFrom, 'numbers');
        expect(info.writesBack, isFalse);
        expect(info.saveFormat, SheetFormat.xlsx);
        expect(info.sheets, hasLength(count));
        final before = _snapshot(book);
        expect(before.values.map((v) => v.$2), contains(expected));
        if (name == 'Numbers_2.numbers') {
          expect(book.cell(0, 1, 1).text, 'B2');
          expect(book.cell(0, 1, 3).text, '3');
        }
        if (name.startsWith('testNumbers')) {
          final i = info.sheets.indexWhere(
            (s) => s.name.endsWith('Account Categories'),
          );
          expect(book.cell(i, 1, 1).text, '-872.4');
        }
        if (name == 'issue-102-v15.1.numbers') {
          expect(book.cell(0, 1, 2).text, '37210');
        }
        await book.save('$path.xlsx', SheetFormat.xlsx);
        final copy = await SheetCore.open('$path.xlsx');
        addTearDown(copy.close);
        expect(
          copy.info().sheets.map((s) => s.name),
          info.sheets.map((s) => s.name),
        );
        expect(_snapshot(copy), before);
        expect(
          await copy.exportPdf('$path.pdf', fontDirs: exportFontDirs()),
          greaterThan(0),
        );
      }
    });
  }
}

Map<(int, int, int), (String, String)> _snapshot(SheetBook book) {
  final result = <(int, int, int), (String, String)>{};
  final sheets = book.info().sheets;
  for (var i = 0; i < sheets.length; i++) {
    final range = sheets[i].used;
    if (range == null) continue;
    expect(range.rows * range.cols, lessThan(10000));
    for (var r = range.r0; r <= range.r1; r++) {
      for (var c = range.c0; c <= range.c1; c++) {
        final cell = book.cell(i, r, c);
        expect(cell.formula, isFalse);
        if (cell.edit.isNotEmpty) result[(i, r, c)] = (cell.kind, cell.edit);
      }
    }
  }
  return result;
}
