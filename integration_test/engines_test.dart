// Run on an iPhone simulator, an iPhone or an Android phone with:
//   flutter test integration_test/engines_test.dart -d <device-id>
//
// Every Rust engine as the app packages it on that platform: each one
// loads, makes a file, saves it and reads it back. Everything lives in one
// temporary folder; the app's documents are never touched.
import 'dart:io';

import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_pdf_core/flutter_pdf_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUpAll(() async {
    root = await (await getTemporaryDirectory()).createTemp('engines_');
  });

  tearDownAll(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  String at(String name) => '${root.path}/$name';

  testWidgets('every engine is packaged with the app', (tester) async {
    expect(PdfCore.nativeVersion, isNotEmpty);
    expect(TextCore.isAvailable, isTrue, reason: 'text');
    expect(SheetCore.isAvailable, isTrue, reason: 'sheet');
    expect(WordCore.isAvailable, isTrue, reason: 'word');
    expect(SlideCore.isAvailable, isTrue, reason: 'slide');
    expect(ArchiveCore.isAvailable, isTrue, reason: 'archive');
  });

  testWidgets('text: saves, reads back, and reads Markdown', (tester) async {
    await tester.runAsync(() async {
      final doc = TextCore.create();
      try {
        await doc.setTextAsync('Rice 50\nDal 80\n');
        await doc.save(at('notes.txt'));
      } finally {
        doc.close();
      }
      expect(File(at('notes.txt')).readAsStringSync(), 'Rice 50\nDal 80\n');
      final again = await TextCore.open(at('notes.txt'));
      try {
        expect(again.text, 'Rice 50\nDal 80\n');
      } finally {
        again.close();
      }
      expect(
        TextCore.markdown('## Hi\n\nSome **bold** text').blocks,
        hasLength(2),
      );
    });
  });

  testWidgets('sheet: calculates, saves and reopens a workbook', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final book = SheetCore.create();
      try {
        book.setCell(0, 0, 0, '40');
        book.setCell(0, 1, 0, '2');
        book.setCell(0, 2, 0, '=A1+A2');
        await book.recalculateAsync();
        expect(book.window(0, 2, 0, 2, 0).cells.first.text, '42');
        await book.save(at('sums.xlsx'), SheetFormat.xlsx);
      } finally {
        book.close();
      }
      final again = await SheetCore.open(at('sums.xlsx'));
      try {
        expect(again.window(0, 2, 0, 2, 0).cells.first.text, '42');
      } finally {
        again.close();
      }
    });
  });

  testWidgets('word: writes and reopens a document', (tester) async {
    await tester.runAsync(() async {
      final doc = WordCore.create();
      try {
        final first = doc.blocks(0, 5).whereType<ParaBlock>().first.id;
        doc.setParagraphs(first, first, [
          NewParagraph([TextEdit('Dear Sir,', const RunStyle())]),
          NewParagraph([TextEdit('I need two days off.', const RunStyle())]),
        ]);
        await doc.save(at('letter.docx'));
      } finally {
        doc.close();
      }
      final again = await WordCore.open(at('letter.docx'));
      try {
        final text = await again.plainTextAsync();
        expect(text, contains('Dear Sir,'));
        expect(text, contains('I need two days off.'));
      } finally {
        again.close();
      }
    });
  });

  testWidgets('slides: makes and reopens a presentation', (tester) async {
    await tester.runAsync(() async {
      final deck = SlideCore.create();
      try {
        deck.addSlide(after: 0);
        await deck.save(at('talk.pptx'));
      } finally {
        deck.close();
      }
      final again = await SlideCore.open(at('talk.pptx'));
      try {
        expect(again.info().slideCount, 2);
      } finally {
        again.close();
      }
    });
  });

  testWidgets('archive and PDF: packs a ZIP and makes a PDF', (tester) async {
    await tester.runAsync(() async {
      File(at('list.txt')).writeAsStringSync('milk\n');
      await ArchiveCore.createAsync([
        ArchiveSource(at('list.txt')),
      ], at('bundle.zip'));
      expect(ArchiveCore.list(at('bundle.zip')).entries, hasLength(1));

      final picture = at('page.jpg');
      File(
        picture,
      ).writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 24)));
      await PdfCore.imagesToPdfAsync(
        [picture],
        at('page.pdf'),
        pageSizePoints: const PdfPageSize(72, 72),
      );
      expect(await PdfCore.pageCountAsync(at('page.pdf')), 1);
    });
  });
}
