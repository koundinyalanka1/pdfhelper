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
  'Keynote_1.key': (2, 'Titre'),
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
  for (var i = 2; i <= 6; i++) 'Keynote_$i.key',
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
        String slideText(int i) => deck
            .scene(i)
            .items
            .expand((item) => item.text?.paragraphs ?? const <String>[])
            .join(' ');
        if (name == 'Keynote_1.key') {
          expect(slideText(0), contains('Titre'));
          expect(slideText(1), contains('Page 2'));
          expect(slideText(1), contains('item 1'));
        }
        if (count == 3) {
          expect(slideText(0), contains(expected));
          expect(slideText(1), contains('Slide 1'));
          expect(slideText(2), contains('Cell one'));
        }
        expect(await deck.save('$path.odp'), 'odp');
        final copy = await SlideCore.open('$path.odp');
        addTearDown(copy.close);
        expect(copy.info().slideCount, count);
        expect(copy.plainText(), text);
        // These titles inherit their positions from different generations
        // of Keynote master slides. Preserve the layout without master text.
        if (name == 'Keynote_1.key' || name == 'testKeynote.key') {
          final title = copy
              .scene(0)
              .items
              .firstWhere(
                (item) => item.text?.paragraphs.contains(expected) == true,
              );
          expect(title.editable, isTrue);
          final early = name == 'Keynote_1.key';
          expect(title.x, closeTo(early ? 78 : 100, 0.01));
          expect(title.y, closeTo(early ? 101 : 129, 0.01));
        }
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
        void checkTableFormatting(SheetBook source) {
          void check(
            int sheet,
            int row,
            int column,
            String text,
            String format,
          ) {
            final cell = source.cell(sheet, row, column);
            expect(cell.kind, 'n');
            expect(cell.text, text);
            expect(cell.numFmt, format);
          }

          if (name == 'issue-102-v15.1.numbers') {
            check(0, 1, 2, '2001-11-15', 'yyyy-mm-dd');
          }
          if (name == 'testMultipleSheets.numbers') {
            // The default Excel width cut this label off in the grid and
            // when printing the converted workbook from LibreOffice.
            expect(source.cell(1, 0, 4).text, 'Beginning Balance');
            expect(source.layout(1).cols[4]?.width, greaterThanOrEqualTo(20));
            check(8, 0, 1, '2009-01-02', 'yyyy-mm-dd');
            check(8, 0, 2, '219:00:00', '[h]:mm:ss');
            expect(source.cell(8, 0, 2).edit, '219:00:00');
          }
        }

        checkTableFormatting(book);
        await book.save('$path.xlsx', SheetFormat.xlsx);
        final copy = await SheetCore.open('$path.xlsx');
        addTearDown(copy.close);
        expect(
          copy.info().sheets.map((s) => s.name),
          info.sheets.map((s) => s.name),
        );
        expect(_snapshot(copy), before);
        checkTableFormatting(copy);
        expect(
          await copy.exportPdf('$path.pdf', fontDirs: exportFontDirs()),
          greaterThan(0),
        );
        if (name == 'testMultipleSheets.numbers') {
          // Perform new calculations on the converted cells, then change
          // the elapsed time in the formula bar and recalculate.
          copy.setCell(8, 0, 5, '=YEAR(B1)');
          copy.setCell(8, 0, 6, '=C1*24');
          expect(copy.cell(8, 0, 5).text, '2009');
          expect(copy.cell(8, 0, 6).text, '219');
          copy.setCell(8, 0, 2, '36:30:00');
          expect(copy.cell(8, 0, 2).text, '36:30:00');
          expect(copy.cell(8, 0, 6).text, '36.5');
        }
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
