import 'dart:io';

import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/models/doc_kind.dart';
import 'package:pdfhelper/services/document_router.dart';

/// Opt-in round trips for a local folder of known readable documents.
/// This suite never writes to the sample folder or logs document text.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final root = Platform.environment['DOCHELPER_PAGE_SAMPLES'];
  if (root == null || root.isEmpty) {
    test('local page imports', () {}, skip: 'Set DOCHELPER_PAGE_SAMPLES');
    return;
  }
  final samples =
      Directory(root)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where(
            (file) => DocKind.importedPageExtensions.contains(
              DocKind.extensionOf(file.path),
            ),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (samples.isEmpty) {
    test('local page imports', () => fail('No page samples in the folder.'));
    return;
  }
  for (final file in samples) {
    final name = file.uri.pathSegments.last;
    test('open, convert, reopen and export $name', () async {
      expect(await DocumentRouter.resolveKind(file.path), DocKind.slides);
      final original = await file.readAsBytes();
      final scratch = await Directory.systemTemp.createTemp('page_import_');
      addTearDown(() => scratch.delete(recursive: true));
      final deck = await SlideCore.open(file.path);
      addTearDown(deck.close);
      final info = deck.info();
      expect(info.writesBack, isFalse);
      expect(info.saveFormat, 'odp');
      expect(info.slideCount, greaterThan(0));
      final counts = _objectCounts(deck);
      expect(counts.any((count) => count > 0), isTrue);
      final text = deck.plainText();

      // Check the reading order and content against known public fixtures
      // as well as comparing before and after the conversion.
      if (name.endsWith('ooo41061-1.sxi')) {
        expect(info.slideCount, 26);
        expect(text, contains('OOoCon 2004 - Berlin'));
      } else if (name.endsWith('sample1.xps')) {
        expect(text, contains('Sample xps file for SDK sample'));
        expect(counts, [5]);
      } else if (name == 'test.vsdx' && original.length == 32350) {
        // Apache POI's five-pointed star lives only in the master part.
        expect(
          deck
              .scene(0)
              .items
              .expand((item) => item.paths)
              .any((path) => path.cmds.length == 11),
          isTrue,
        );
      } else if (name.endsWith('test_text_extraction.vsdx')) {
        for (final label in [
          'Text here',
          'Text there',
          'Text, text, everywhere!',
          'Router here',
        ]) {
          expect(text, contains(label));
        }
      }
      final path = '${scratch.path}/converted.odp';
      expect(await deck.save(path), 'odp');
      final saved = await SlideCore.open(path);
      addTearDown(saved.close);
      expect(saved.info().format, 'odp');
      expect(saved.info().writesBack, isTrue);
      expect(_objectCounts(saved), counts);
      expect(saved.plainText(), text);
      expect(
        await saved.exportPdf('${scratch.path}/converted.pdf', hidden: true),
        info.slideCount,
      );
      expect(await file.readAsBytes(), original);
    });
  }
}

List<int> _objectCounts(SlideDeck deck) {
  final count = deck.info().slideCount;
  return [for (var i = 0; i < count; i++) deck.scene(i).items.length];
}
