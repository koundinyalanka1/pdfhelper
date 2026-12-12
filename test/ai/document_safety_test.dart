import 'dart:convert';
import 'dart:io';

import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pdfhelper/ai/doc_tools.dart';
import 'package:pdfhelper/ai/document_index.dart';
import 'package:pdfhelper/services/engine_backups.dart';
import 'package:pdfhelper/services/library_service.dart';
import 'package:pdfhelper/ai/ai_service.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/services/pdf_core_service.dart';
import 'package:pdfhelper/services/document_save_service.dart';
import 'package:pdfhelper/services/public_pdf_save_service.dart';
import 'package:flutter/services.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TestPaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  TestPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

// Native integration tests. Run with all six host libraries configured.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String root;
  Future<Map<String, dynamic>> invoke(
    String tool,
    Map<String, dynamic> args, {
    String? activeDocumentPath,
  }) => DocHelperTools.execute(
    tool,
    args,
    activeDocumentPath: activeDocumentPath,
    confirmEdit: (_) async => true,
  );
  final originalProvider = PathProviderPlatform.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = (await Directory.systemTemp.createTemp('dh_review_')).path;
    PathProviderPlatform.instance = TestPaths(root);
  });
  tearDown(() async {
    PathProviderPlatform.instance = originalProvider;
    LibraryService.resetForTesting();
    await Directory(root).delete(recursive: true);
  });
  group(
    'Native document integrity',
    () {
      test('text, missing payload', () async {
        final f = File('$root/note.txt')..writeAsStringSync('keep this');
        final r = await invoke('text_edit', {
          'action': 'set_text',
          'path': f.path,
        });
        expect(r['ok'], isFalse);
        expect(f.readAsStringSync(), 'keep this');
      });
      test('a read cursor never splits an emoji', () async {
        final source = '${'x' * 399}😃 more';
        final f = File('$root/unicode.txt')..writeAsStringSync(source);
        final first = await invoke('read_document', {
          'path': f.path,
          'max_chars': 400,
        });
        final next = await invoke('read_document', {
          'path': f.path,
          'cursor': first['next_cursor'],
        });
        expect(first['text'], 'x' * 399);
        expect(next['text'], '😃 more');
        expect(next['truncated'], isFalse);
      });
      test('legacy encoding', () async {
        final f = File('$root/western.txt')
          ..writeAsBytesSync(latin1.encode('café Noël'));
        final d = await TextCore.open(f.path);
        expect(d.info().encoding, 'windows-1252');
        d.close();
        final r = await invoke('text_edit', {
          'action': 'append',
          'path': f.path,
          'text': ' 東京',
        });
        expect(r['ok'], isTrue, reason: '$r');
        expect(latin1.decode(f.readAsBytesSync()), 'café Noël');
        expect(
          File(r['saved_path'] as String).readAsStringSync(),
          'café Noël 東京',
        );
      });
      test('backups for documents of the same name', () async {
        final backups = Directory('$root/backups')..createSync();
        expect(TextCore.setBackupDir(backups.path), isTrue);
        for (final folder in ['A', 'B']) {
          Directory('$root/$folder').createSync();
          final f = File('$root/$folder/report.txt')
            ..writeAsStringSync('from $folder');
          final d = await TextCore.open(f.path);
          d.setText('new $folder');
          await d.save(f.path);
          d.close();
          expect(
            backups.listSync().whereType<File>().map(
              (f) => f.readAsStringSync(),
            ),
            contains('from $folder'),
          );
        }
        expect(
          backups.listSync().whereType<File>().map((f) => f.readAsStringSync()),
          unorderedEquals(['from A', 'from B']),
        );
        TextCore.setBackupDir('');
        File('$root/backups/legacy.txt').writeAsStringSync('legacy');
        final list = await EngineBackups.list(backups);
        expect(
          list.where((b) => b.name == 'report.txt').map((b) => b.folder),
          unorderedEquals(['A', 'B']),
        );
        expect(list.singleWhere((b) => b.name == 'legacy.txt').folder, isNull);
      });
      test('CSV empty fields and rows', () async {
        final f = File('$root/table.csv')
          ..writeAsStringSync('id,name,dept\n1,Alice,\n2,,\n,,\n');
        final b = await SheetCore.open(f.path);
        b.setCell(0, 1, 1, 'Anne');
        final warnings = await b.save(f.path, b.info().saveFormat);
        b.close();
        expect(warnings, isEmpty);
        expect(f.readAsStringSync(), 'id,name,dept\n1,Anne,\n2,,\n,,\n');
      });
      test('spreadsheet missing coordinates', () async {
        final f = File('$root/table.csv')
          ..writeAsStringSync('name,amount\nAnne,20\n');
        final r = await invoke('sheet_edit', {
          'action': 'delete_rows',
          'path': f.path,
          'sheet_index': 88,
        });
        expect(r['ok'], isFalse);
        expect(f.readAsStringSync(), 'name,amount\nAnne,20\n');
      });
      test('sheet preview coverage', () async {
        final f = File('$root/table.csv')
          ..writeAsStringSync(List.generate(90, (i) => '$i,x').join('\n'));
        final r = await invoke('read_document', {
          'path': f.path,
          'sheet_name': 'missing',
        });
        expect(r['ok'], isFalse);
        final first = await invoke('read_document', {'path': f.path});
        expect(first['truncated'], isTrue);
        final next = await invoke('read_document', {
          'path': f.path,
          'cursor': first['next_cursor'],
        });
        expect(next['truncated'], isFalse);
        expect(
          (next['rows'] as List).length + (first['rows'] as List).length,
          90,
        );
      });
      test('workbook index includes later rows and columns', () async {
        final f = File('$root/wide.csv')
          ..writeAsStringSync('first\n${'\n' * 300}${',' * 35}sentinel');
        final index = await AiDocumentIndex.buildAny(f.path);
        expect(
          index.chunks.map((c) => c.text).join(),
          contains('AJ302=sentinel'),
        );
        expect(index.coverageWarning, isNull);
      });
      test('Word append on formatted text', () async {
        final d = WordCore.create();
        final p = '$root/formatted.docx';
        d.setParagraphs(d.blocks(0, 1).first.id, d.blocks(0, 1).first.id, [
          NewParagraph([
            TextEdit('Bold', const RunStyle(bold: true)),
            TextEdit('Italic', const RunStyle(italic: true)),
          ]),
        ]);
        await d.save(p);
        d.close();
        Future<String> runs() async {
          final w = await WordCore.open(p);
          final result = (w.blocks(0, 1).first as ParaBlock).inlines
              .whereType<TextInline>()
              .map((t) => [t.text, t.style.bold, t.style.italic])
              .toList();
          w.close();
          return '$result';
        }

        final before = await runs();
        final r = await invoke('word_edit', {
          'action': 'append_paragraph',
          'path': p,
          'text': 'End',
        });
        expect(r['ok'], isTrue, reason: '$r');
        expect(await runs(), before);
      });
      test('Word long document', () async {
        final made = await invoke('word_edit', {
          'action': 'create',
          'paragraphs': List.generate(1002, (i) => 'p${i + 1}'),
        });
        final p = made['saved_path'] as String;
        final read = await invoke('read_document', {
          'path': p,
          'max_chars': 8000,
        });
        expect(read['truncated'], isTrue);
        final next = await invoke('read_document', {
          'path': p,
          'cursor': read['next_cursor'],
        });
        expect((next['paragraphs'] as List).first['text'], 'p121');
        final r = await invoke('word_edit', {
          'action': 'append_paragraph',
          'path': p,
          'text': 'End',
        });
        final w = await WordCore.open(p);
        final tail = w
            .blocks(999, 7)
            .whereType<ParaBlock>()
            .map(
              (b) =>
                  b.inlines.whereType<TextInline>().map((i) => i.text).join(),
            )
            .toList();
        expect(r['ok'], isTrue, reason: '$r');
        expect(tail, ['p1000', 'p1001', 'p1002', 'End']);
        w.close();
      });
      test('slides, missing index', () async {
        final made = await invoke('slide_edit', {
          'action': 'create',
          'slides': [
            {'title': 'First', 'notes': 'N1'},
            {'title': 'Second', 'notes': 'N2'},
          ],
        });
        final p = made['saved_path'] as String;
        final r = await invoke('slide_edit', {
          'action': 'delete_slide',
          'path': p,
        });
        final read = await invoke('read_document', {'path': p});
        expect(r['ok'], isFalse);
        expect(read['slide_count'], 2);
      });
      test('Text whole word with earlier overlapping partial match', () async {
        final f = File('$root/query.txt')..writeAsStringSync('ba-a-a');
        final d = await TextCore.open(f.path);
        final exact = d.find('a-a', wholeWord: true, matchCase: true);
        final folded = d.find('a-a', wholeWord: true, matchCase: false);
        expect(exact.length, 1);
        expect(folded.length, 1);
        expect(
          d.replaceAll('a-a', 'found', wholeWord: true, matchCase: true),
          1,
        );
        expect(d.text, 'ba-found');
        d.close();
      });
      test('Archive explicit name conflicts with folder', () async {
        final p = '$root/overlap.zip';
        final a = File('$root/a')..writeAsStringSync('one');
        final b = File('$root/b')..writeAsStringSync('two');
        final sources = [
          ArchiveSource(a.path, name: 'docs'),
          ArchiveSource(b.path, name: 'docs/x.txt'),
        ];
        for (final order in [sources, sources.reversed.toList()]) {
          try {
            await ArchiveCore.createAsync(order, p);
            final listing = await ArchiveCore.listAsync(p);
            final names = listing.entries.map((e) => e.path);
            expect(names.contains('docs') && names.contains('docs/'), isFalse);
          } catch (e) {
            fail('$e');
          }
        }
      });
      test('Archive all entries skipped', () async {
        // Standard ZIP of one file, hello.txt, using BZIP2.
        final f = File('$root/one.zip')
          ..writeAsBytesSync(
            base64Decode(
              'UEsDBC4AAAAMAFddjF3JTQJTNAAAAA4AAAAJAAAAaGVsbG8udHh0QlpoOTFBWSZTWcSiy1kAAACVgEAAIAAKYBGAIAAiBobUIMmIQyhoDSPF3JFOFCQxKLLWQFBLAQIuAy4AAAAMAFddjF3JTQJTNAAAAA4AAAAJAAAAAAAAAAAAAACAAQAAAABoZWxsby50eHRQSwUGAAAAAAEAAQA3AAAAWwAAAAAA',
            ),
          );
        final res = await ArchiveCore.extractAllAsync(f.path, '$root/test');
        final r = await invoke('archive_edit', {
          'action': 'extract_all',
          'path': f.path,
        });
        expect(r['ok'], isFalse);
        expect(r['warnings'], [res.skipped.single.reason]);
        expect(r['output_dir'], endsWith('/one'));
      });
      test('PPTX duplicate slide with speaker notes', () async {
        final made = await invoke('slide_edit', {
          'action': 'create',
          'slides': [
            {'title': 'Welcome', 'notes': 'Speaker text'},
          ],
        });
        final p = made['saved_path'] as String;
        final deck = await SlideCore.open(p);
        deck.duplicateSlide(0);
        await deck.save(p);
        deck.close();
        final w = await SlideCore.open(p);
        expect(await w.notesAsync(0), 'Speaker text');
        expect(await w.notesAsync(1), 'Speaker text');
        w.close();
      });
      test('CSV add sheet', () async {
        final f = File('$root/single.csv')
          ..writeAsStringSync('id,name\n1,Anne\n');
        final r = await invoke('sheet_edit', {
          'action': 'add_sheet',
          'path': f.path,
          'name': 'Extra',
        });
        expect(r['ok'], isTrue, reason: '$r');
        expect(r['format'], 'xlsx');
        final ambiguous = await invoke('sheet_edit', {
          'action': 'delete_rows',
          'path': r['saved_path'],
          'at': 1,
          'count': 1,
        });
        expect(ambiguous['ok'], isFalse);
        final w = await SheetCore.open(r['saved_path'] as String);
        expect(w.info().sheets.length, 2);
        expect(w.cell(0, 1, 1).text, 'Anne');
        expect(f.readAsStringSync(), 'id,name\n1,Anne\n');
        w.close();
      });
      test('PDF read just one page', () async {
        await PdfCoreService.probe();
        final a = 'BT /F1 12 Tf 24 700 Td (First only) Tj ET';
        final b = 'BT /F1 12 Tf 24 700 Td (Second only) Tj ET';
        final objects = [
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
          for (final n in [6, 7])
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents $n 0 R >>',
          '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
          for (final content in [a, b])
            '<< /Length ${content.length} >>\nstream\n$content\nendstream',
        ];
        final out = StringBuffer('%PDF-1.7\n');
        final offsets = <int>[];
        for (final object in objects) {
          offsets.add(out.length);
          out.write('${offsets.length} 0 obj\n$object\nendobj\n');
        }
        final start = out.length;
        out.write('xref\n0 8\n0000000000 65535 f \n');
        for (final offset in offsets) {
          out.write('${offset.toString().padLeft(10, "0")} 00000 n \n');
        }
        out.write(
          'trailer\n<< /Size 8 /Root 1 0 R >>\nstartxref\n$start\n%%EOF\n',
        );
        final f = File('$root/two.pdf')..writeAsStringSync(out.toString());
        for (final range in ['0', '3', '2-1', '1,2', 'invalid']) {
          final result = await invoke('read_document', {
            'path': f.path,
            'page_range': range,
          });
          expect(result['ok'], isFalse, reason: '$result');
        }
        for (final i in ['1', '2']) {
          final r = await invoke('read_document', {
            'path': f.path,
            'page_range': i,
          });
          expect(
            r['text'],
            i == '1' ? '[p. 1] First only' : '[p. 2] Second only',
            reason: '$r',
          );
        }
      });
      test('Active document index after an edit', () async {
        final f = File('$root/index.txt')..writeAsStringSync('Original text.');
        LiteRtGemmaRuntime.availableOverride = false;
        final ai = AiService.instance;
        try {
          final index = await ai.openDocument(f.path);
          final edit = await invoke('text_edit', {
            'path': f.path,
            'action': 'set_text',
            'text': 'Updated text.',
          });
          final now = await ai.openDocument(f.path);
          expect(edit['ok'], isTrue);
          expect(identical(index, now), isFalse);
          expect(now.chunks.first.text, 'Updated text.');
        } finally {
          ai.closeDocument();
          LiteRtGemmaRuntime.availableOverride = null;
        }
      });
      test('Failed Android publication', () async {
        const channel = MethodChannel('com.yourmateapps.pdfhelper/storage');
        PublicPdfSaveService.resetForTesting();
        DocumentSaveService.publishOverride = true;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final attempts = <String>[];
        var full = true;
        const target = '/storage/emulated/0/Documents/DocHelper/local.txt';
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getStorageInfo') {
            return {'sdkInt': 35, 'roots': <String>[], 'hasFullAccess': true};
          }
          if (call.method == 'savePublicPdf' ||
              call.method == 'updatePublicFile') {
            attempts.add(call.arguments['location'] as String? ?? 'update');
            if (full) {
              throw PlatformException(
                code: 'WRITE_FAILED',
                message: 'No space in destination',
              );
            }
            return {
              'uri': 'content://media/42',
              'name': 'local.txt',
              'publicPath': target,
            };
          }
          throw UnsupportedError(call.method);
        });
        try {
          final f = File('$root/local.txt')..writeAsStringSync('before');
          final r = await invoke('text_edit', {
            'action': 'set_text',
            'text': 'after',
            'path': f.path,
          });
          expect(attempts, ['Downloads']);
          expect(r['local_saved'], isTrue);
          expect(r['ok'], isFalse);
          expect(r['publication'], 'failed');
          expect(f.readAsStringSync(), 'after');
          full = false;
          final initial = await DocHelperTools.publishSavedFile(
            f.path,
            'Documents',
          );
          expect(initial['public_path'], target, reason: '$initial');
          full = true;
          final update = await invoke('text_edit', {
            'action': 'append',
            'text': ' once',
            'path': f.path,
          });
          expect(update['publication'], 'failed');
          full = false;
          final retry = await DocHelperTools.publishSavedFile(
            f.path,
            'Documents',
          );
          expect(retry['publication'], 'published');
          expect(attempts, ['Downloads', 'Documents', 'update', 'update']);
          expect(f.readAsStringSync(), 'after once');
        } finally {
          DocumentSaveService.publishOverride = null;
          messenger.setMockMethodCallHandler(channel, null);
        }
      });
      test('Sheet encoding', () async {
        final f = File('$root/accent.csv')
          ..writeAsBytesSync(latin1.encode('id,name\n1,café\n2,Noël\n'));
        final book = await SheetCore.open(f.path);
        book.setCell(0, 2, 1, '東京');
        await expectLater(
          book.save(f.path, book.info().saveFormat),
          throwsA(isA<SheetCoreException>()),
        );
        book.close();
        expect(latin1.decode(f.readAsBytesSync()), 'id,name\n1,café\n2,Noël\n');
      });
      test('save a Unicode workbook without replacing a legacy CSV', () async {
        final f = File('$root/accent.csv')
          ..writeAsBytesSync(latin1.encode('id,name\n1,café\n2,Noël\n'));
        final r = await invoke('sheet_edit', {
          'action': 'set_cells',
          'path': f.path,
          'as_xlsx': true,
          'cells': [
            {'ref': 'B3', 'value': '東京'},
          ],
        });
        expect(r['ok'], isTrue, reason: '$r');
        expect(r['format'], 'xlsx');
        final book = await SheetCore.open(r['saved_path'] as String);
        expect(book.cell(0, 2, 1).text, '東京');
        book.close();
        expect(latin1.decode(f.readAsBytesSync()), 'id,name\n1,café\n2,Noël\n');
      });
      test('Word find versus replace across styles', () async {
        final p = '$root/styled.docx';
        final initial = WordCore.create();
        final id = initial.blocks(0, 1).first.id;
        initial.setParagraphs(id, id, [
          NewParagraph([
            TextEdit('rain', const RunStyle(bold: true)),
            TextEdit('bow', const RunStyle(italic: true)),
          ]),
        ]);
        await initial.save(p);
        initial.close();
        for (final query in ['rainbow', 'rain']) {
          final d = await WordCore.open(p);
          final found = d.find(query, wholeWord: true);
          final replaced = d.replaceAll(query, 'sky', wholeWord: true);
          final text = await d.plainTextAsync();
          d.close();
          expect(found.length, replaced.count);
          expect(text.trim(), query == 'rainbow' ? 'sky' : 'rainbow');
        }
      });
      test('Library contains two ambiguous file names', () async {
        LibraryService.resetForTesting();
        final files = <File>[];
        for (final folder in ['A', 'B']) {
          Directory('$root/$folder').createSync();
          files.add(
            File('$root/$folder/report.txt')..writeAsStringSync(folder),
          );
        }
        File('$root/pdf_library_cache.json').writeAsStringSync(
          jsonEncode({
            'files': [
              for (final file in files) {'p': file.path, 'n': 'report.txt'},
            ],
          }),
        );
        expect((await LibraryService.cached()).length, 2);
        final r = await invoke('text_edit', {
          'action': 'set_text',
          'text': 'edited',
          'path': 'report.txt',
        }, activeDocumentPath: files[1].path);
        expect(r['ok'], isFalse);
        expect(r['choices'], hasLength(2));
        // The active file might not have appeared in the library scan yet.
        LibraryService.resetForTesting();
        File('$root/pdf_library_cache.json').writeAsStringSync(
          jsonEncode({
            'files': [
              {'p': files.first.path, 'n': 'report.txt'},
            ],
          }),
        );
        expect((await LibraryService.cached()).length, 1);
        final stale = await invoke('text_edit', {
          'action': 'set_text',
          'text': 'edited',
          'path': 'report.txt',
        }, activeDocumentPath: files.last.path);
        expect(stale['choices'], hasLength(2));
        expect(files.map((f) => f.readAsStringSync()), ['A', 'B']);
        LibraryService.resetForTesting();
      });

      test(
        'confirmation is required and cannot overwrite a newer revision',
        () async {
          final file = File('$root/test.txt')..writeAsStringSync('original');
          final args = {
            'action': 'set_text',
            'path': file.path,
            'text': 'changed',
          };
          final blocked = await DocHelperTools.execute('text_edit', args);
          expect(blocked['ok'], isFalse);
          expect(file.readAsStringSync(), 'original');
          final cancelled = await DocHelperTools.execute(
            'text_edit',
            args,
            confirmEdit: (_) async => false,
          );
          expect(cancelled['ok'], isFalse);
          expect(file.readAsStringSync(), 'original');
          final conflict = await DocHelperTools.execute(
            'text_edit',
            args,
            confirmEdit: (change) async {
              expect(change.path, file.path);
              expect(change.details, contains('changed'));
              file.writeAsStringSync('external edit');
              return true;
            },
          );
          expect(conflict['ok'], isFalse);
          expect(file.readAsStringSync(), 'external edit');
        },
      );
      test(
        'invalid cells, sheet selection and row counts reject the entire batch',
        () async {
          final file = File('$root/table.csv')..writeAsStringSync('a,b\n1,2\n');
          for (final op in [
            {'action': 'delete_rows', 'at': 0, 'count': 0},
            {'action': 'delete_rows', 'at': 0, 'count': 1, 'sheet_index': 88},
            {
              'action': 'set_cells',
              'cells': [
                {'ref': 'A1', 'value': 'bad'},
                {'ref': 'B1'},
              ],
            },
            {
              'action': 'set_cells',
              'cells': [
                {'ref': 'A1', 'value': 'bad'},
                {'ref': 'XFE1', 'value': 'bad'},
              ],
            },
          ]) {
            final r = await invoke('sheet_edit', {'path': file.path, ...op});
            expect(r['ok'], isFalse, reason: '$r');
            expect(file.readAsStringSync(), 'a,b\n1,2\n');
          }
        },
      );
    },
    skip:
        !WordCore.isAvailable ||
        !SheetCore.isAvailable ||
        !SlideCore.isAvailable ||
        !TextCore.isAvailable ||
        !ArchiveCore.isAvailable ||
        Platform.environment['PDF_CORE_LIB_PATH'] == null,
  );
}
