// Run with flutter test integration_test/editor_workflows_test.dart -d <device>.
// The packaged PDF library has its own suite in pdf_workflows_test.dart.
import 'dart:io';

import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('packaged editors save and reopen documents', (tester) async {
    await tester.runAsync(() async {
      final root = await (await getTemporaryDirectory()).createTemp(
        'dochelper_',
      );
      try {
        await checkEditors(root);
      } finally {
        await root.delete(recursive: true);
      }
    });
  });
}

/// Also usable with host libraries and a temporary directory.
Future<void> checkEditors(Directory root) async {
  final note = File('${root.path}/letter.txt')..writeAsStringSync('Draft');
  final text = await TextCore.open(note.path);
  try {
    text.setText('Finished');
    await text.save(note.path);
  } finally {
    text.close();
  }
  final finished = await TextCore.open(note.path);
  try {
    expect(finished.text, 'Finished');
  } finally {
    finished.close();
  }

  final table = File('${root.path}/book.csv')
    ..writeAsStringSync('id,name,\n1,Anne,\n');
  final book = await SheetCore.open(table.path);
  try {
    book.setCell(0, 1, 1, 'Ravi');
    await book.save(table.path, SheetFormat.csv);
  } finally {
    book.close();
  }
  final saved = await SheetCore.open(table.path);
  try {
    expect(saved.cell(0, 1, 1).text, 'Ravi');
    expect(table.readAsStringSync(), 'id,name,\n1,Ravi,\n');
  } finally {
    saved.close();
  }

  final letter = '${root.path}/letter.docx';
  final document = WordCore.create();
  try {
    document.appendParagraph(const NewParagraph([TextEdit('End', RunStyle())]));
    await document.save(letter);
  } finally {
    document.close();
  }
  final reopened = await WordCore.open(letter);
  try {
    expect(reopened.blocks(0, 5).whereType<ParaBlock>().last.text, 'End');
  } finally {
    reopened.close();
  }

  final slides = '${root.path}/talk.pptx';
  final deck = SlideCore.create();
  try {
    deck.setNotes(0, 'Notes');
    deck.duplicateSlide(0);
    await deck.save(slides);
  } finally {
    deck.close();
  }
  final copy = await SlideCore.open(slides);
  try {
    expect(await copy.notesAsync(1), 'Notes');
  } finally {
    copy.close();
  }

  final zip = '${root.path}/documents.zip';
  await ArchiveCore.createAsync([
    ArchiveSource(note.path, name: 'docs'),
    ArchiveSource(table.path, name: 'docs/book.csv'),
  ], zip);
  final result = await ArchiveCore.extractAllAsync(
    zip,
    '${root.path}/extracted',
  );
  expect(result.written, hasLength(2));
  expect(result.skipped, isEmpty);
}
