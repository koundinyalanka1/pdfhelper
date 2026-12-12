import 'dart:io';

import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// Optional local XLSB samples from calamine's tests. Converted copies
/// stay in a private temporary directory, separate from the originals.
void main() {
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
