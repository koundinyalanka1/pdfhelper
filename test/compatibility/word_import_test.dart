import 'dart:io';

import 'package:flutter_pdf_core/flutter_pdf_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:pdfhelper/models/doc_kind.dart';
import 'package:pdfhelper/services/document_router.dart';
import 'package:pdfhelper/services/export_fonts.dart';

// Public fixtures from LibreOffice core, Apache Tika and hwpxlib. Supply
// copies in a separate directory. No fixture is shipped with the app.
const _worksText = 'Microsoft Works Word Processor 7.0';
const _body = {
  'WP3.wpd': 'This is a file created by WP 2.1.3',
  'WP5.wp': 'page 2',
  'WP6.wpd': 'Foo',
  'testWordPerfect.wpd': 'AND FURTHER',
  'testWordPerfect_5_0.wp': 'phone call to Lucid',
  'testWordPerfect_5_1.wp': 'Western Gulf of Alaska',
  'testWORKS.wps': _worksText,
  'testWORKS2000.wps': _worksText,
  'testWORKSWordProcessor3.0.wps': _worksText,
  'testWORKSWordProcessor4.0.wps': _worksText,
  'Pages_4.pages': 'Document Liberation link.',
  'Pages_5.pages': 'A5 page.',
  'testHWP_5.0.hwp': '테스트',
  'testHWP-v5b.hwp': '컨텐츠 분석 툴킷',
  'SimpleTable.hwpx': '1\n2\n3',
  'MultiColumn.hwpx': '10',
  'ChangeTrack.hwpx': '인간은',
  'Word_5.0_DOS.doc': 'Microsoft Word for DOS 5.0',
  'Write_3.1.wri': 'Test document for Write conversion',
  'testMSWriteFile.wri': 'Requestor',
  'testStarOffice-6.0-writer.sxw': 'Example Text',
};

const _refused = {
  'Works_3.0.wps': 'No readable body text',
  'Works_4.5.wps': 'No readable body text',
  'Works_5.0.wps': 'No readable body text',
  'Works_6.0.wps': 'No readable body text',
  'HeaderFooter.hwpx': 'No readable body text',
  'testHWP-v5-dist.hwp': 'Protected Hangul',
  'WP1.wpd': null,
  'WP4.wp': null,
  'Works_2.00A_DOS.wps': null,
  'testHWP_3.0.hwp': null,
  'Writer_3.1.sdw': null,
  'PocketWord.psw': null,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['DOCHELPER_WORD_SAMPLES'];
  if (root == null || root.isEmpty) {
    test('local word imports', () {}, skip: 'Set DOCHELPER_WORD_SAMPLES');
    return;
  }
  for (final name in [..._body.keys, ..._refused.keys]) {
    test(name, () async {
      final file = File('$root/$name');
      final original = await file.readAsBytes();
      addTearDown(() async => expect(await file.readAsBytes(), original));
      if (_refused.containsKey(name)) {
        final reason = _refused[name];
        await expectLater(
          WordCore.open(file.path),
          throwsA(
            isA<WordCoreException>()
                .having((e) => e.code, 'code', 'UNSUPPORTED')
                .having(
                  (e) => e.message,
                  'message',
                  reason == null ? isNotEmpty : contains(reason),
                ),
          ),
        );
        return;
      }

      expect(await DocumentRouter.resolveKind(file.path), DocKind.word);
      final doc = await WordCore.open(file.path);
      addTearDown(doc.close);
      expect(doc.info().writesBack, isFalse);
      expect(doc.info().saveFormat, 'docx');
      final text = doc.plainText();
      expect(text, contains(_body[name]!));
      if (name == 'WP3.wpd') expect(text, contains('second column'));
      if (name == 'testWordPerfect.wpd') {
        expect(text, isNot(contains('this was deleted')));
      }
      if (name == 'testWORKSWordProcessor3.0.wps') {
        expect(text, isNot(contains('ColorSet')));
      }
      if (name == 'Pages_4.pages') expect(text, isNot(contains('Lorem ipsum')));
      if (name == 'ChangeTrack.hwpx') expect(text, isNot(contains('추적')));

      final scratch = await Directory.systemTemp.createTemp('word_import_');
      addTearDown(() => scratch.delete(recursive: true));
      final path = '${scratch.path}/converted.docx';
      expect(await doc.save(path), 'docx');
      final saved = await WordCore.open(path);
      addTearDown(saved.close);
      expect(saved.info().writesBack, isTrue);
      expect(saved.plainText(), text);
      final pdf = '${scratch.path}/converted.pdf';
      expect(
        await saved.exportPdf(pdf, fontDirs: exportFontDirs()),
        greaterThan(0),
      );
      // A PDF with missing glyphs may have the right number of pages.
      // Ignore whitespace introduced by line wrapping and column breaks.
      String compact(String s) => s.replaceAll(RegExp(r'\s+'), '');
      expect(
        compact(PdfCore.extractText(pdf)),
        contains(compact(_body[name]!)),
      );
    });
  }
}
