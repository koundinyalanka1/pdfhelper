import 'dart:io';

import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// Optional local XLSB samples from calamine's tests. Converted copies
/// stay in a private temporary directory, separate from the originals.
void main() {
  // The public Apache POI test-data/spreadsheet fixtures are optional.
  final early = Platform.environment['DOCHELPER_XLS_SAMPLES'];
  if (early != null && early.isNotEmpty) {
    for (final (version, formulas) in [(3, 39), (4, 157), (5, 37), (95, 37)]) {
      test('Excel $version preserves all $formulas formulas after recalculation', () async {
        final file = File('$early/testEXCEL_$version.xls');
        final before = file.readAsBytesSync();
        final work = Directory.systemTemp.createTempSync('xls');
        addTearDown(() => work.deleteSync(recursive: true));
        final path = '${work.path}/converted.xlsx';
        final source = await SheetCore.open(file.path);
        try {
          expect(source.info().writesBack, isFalse);
          final sheets = source.info().sheets;
          await source.save(path, SheetFormat.xlsx);
          final copy = await SheetCore.open(path);
          try {
            copy.recalculate();
            expect(copy.info().sheets.length, sheets.length);
            var count = 0;
            for (final (index, sheet) in sheets.indexed) {
              final area = sheet.used;
              if (area == null) continue;
              expect(area.rows * area.cols, lessThan(10000));
              for (var r = area.r0; r <= area.r1; r++) {
                for (var c = area.c0; c <= area.c1; c++) {
                  final original = source.cell(index, r, c);
                  final current = copy.cell(index, r, c);
                  final where = '${sheet.name}!${cellName(r, c)}';
                  expect(current.text, original.text, reason: where);
                  expect(current.formula, original.formula, reason: where);
                  if (current.formula) count++;
                }
              }
            }
            expect(count, formulas);
          } finally {
            copy.close();
          }
        } finally {
          source.close();
        }
        expect(file.readAsBytesSync(), before);
      });
    }
  }

  final dir = Platform.environment['DOCHELPER_XLSB_SAMPLES'];
  if (dir == null || dir.isEmpty) {
    test('local XLSB conversion', () {}, skip: 'Set DOCHELPER_XLSB_SAMPLES');
    return;
  }
  for (final file in Directory(dir).listSync().whereType<File>().where(
    (f) => f.path.toLowerCase().endsWith('.xlsb'),
  )) {
    final name = file.uri.pathSegments.last;
    test('open, convert and reopen $name', () async {
      final work = Directory.systemTemp.createTempSync('xlsb');
      addTearDown(() => work.deleteSync(recursive: true));
      final path = '${work.path}/copy.xlsx';
      final source = await SheetCore.open(file.path);
      final count = source.info().sheets.length;
      try {
        expect(source.info().writesBack, isFalse);
        await source.save(path, SheetFormat.xlsx);
      } finally {
        source.close();
      }
      final copy = await SheetCore.open(path);
      try {
        expect(copy.info().sheets.length, count);
        if (name == 'formula_values.xlsb') {
          expect(copy.cell(0, 0, 0).formula, isTrue);
          expect(copy.cell(0, 0, 0).text, '3');
          expect(copy.cell(0, 1, 0).formula, isFalse);
          expect(copy.cell(0, 2, 0).formula, isTrue);
        }
        if (name == 'issues.xlsb') {
          expect(copy.cell(0, 3, 0).formula, isTrue);
          copy.setCell(0, 0, 0, '20');
          copy.setCell(0, 1, 0, '5');
          expect(copy.cell(0, 3, 0).text, 'TRUE');
        }
      } finally {
        copy.close();
      }
    });
  }
}
