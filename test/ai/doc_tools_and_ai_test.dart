import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pdfhelper/ai/ai_model.dart';
import 'package:pdfhelper/ai/ai_model_catalog.dart';
import 'package:pdfhelper/ai/doc_tools.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/ai/model_store.dart';
import 'package:pdfhelper/ai/sha256_file.dart';
import 'package:pdfhelper/ai/web_search_tool.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/ai_models_screen.dart';
import 'package:pdfhelper/screens/ai_screen.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TempPathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _TempPathProvider(this.root);
  final Directory root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root.path;

  @override
  Future<String?> getApplicationSupportPath() async => root.path;

  @override
  Future<String?> getTemporaryPath() async => root.path;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LiteRtGemmaRuntime.availableOverride = false;
    tempDir = await Directory.systemTemp.createTemp('dochelper_ai_test_');
    PathProviderPlatform.instance = _TempPathProvider(tempDir);
  });

  tearDown(() async {
    LiteRtGemmaRuntime.availableOverride = null;
    LiteRtGemmaRuntime.skipBundleValidationForTesting = false;
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  group('DocHelperTools schemas & helpers', () {
    test('declares 9 document tools offline and 11 with web search', () {
      final offline = DocHelperTools.declarations(enableWebSearch: false);
      final online = DocHelperTools.declarations(enableWebSearch: true);

      expect(offline.map((t) => t.name), [
        'list_files',
        'read_document',
        'search_document',
        'word_edit',
        'sheet_edit',
        'slide_edit',
        'text_edit',
        'pdf_edit',
        'archive_edit',
      ]);
      expect(online.length, offline.length + 2);
      expect(online.map((t) => t.name), containsAll(['web_search', 'fetch_webpage']));
    });

    test('parseA1 parses standard and multi-letter cell refs', () {
      expect(DocHelperTools.parseA1('A1'), (row: 0, col: 0));
      expect(DocHelperTools.parseA1('C5'), (row: 4, col: 2));
      expect(DocHelperTools.parseA1('AA10'), (row: 9, col: 26));
      expect(DocHelperTools.parseA1('bad'), isNull);
      expect(DocHelperTools.parseA1('A0'), isNull);
    });

    test('parseCellsArg & parseStringList handle canonical lists and flattened strings', () {
      final fromList = DocHelperTools.parseCellsArg([
        {'ref': 'a1', 'value': 'Item'},
        {'ref': 'B2', 'value': '=SUM(B1:B1)'},
      ]);
      expect(fromList, [
        (ref: 'A1', value: 'Item'),
        (ref: 'B2', value: '=SUM(B1:B1)'),
      ]);

      final fromStr = DocHelperTools.parseCellsArg(
        'A1=Item,B1=Cost,A2=Rent,B2=12000,A3=Total,B3==SUM(B2,B2)',
      );
      expect(fromStr.length, 6);
      expect(fromStr.last, (ref: 'B3', value: '=SUM(B2,B2)'));

      expect(
        DocHelperTools.parseStringList('Para 1\n\nPara 2'),
        ['Para 1', 'Para 2'],
      );
    });

    test('blocks web search when allowWebSearch is false', () async {
      final res = await DocHelperTools.execute(
        'web_search',
        {'query': 'test'},
        allowWebSearch: false,
      );
      expect(res['ok'], isFalse);
      expect('${res['error']}', contains('Web search is turned off'));
    });
  });

  group('WebSearchTool', () {
    test('strips scripts/styles and decodes HTML entities', () {
      const html =
          '<html><head><style>body{color:red}</style><script>alert(1)</script></head>'
          '<body><h1>Hello &amp; Welcome</h1><p>Line 1<br>Line 2 &quot;ok&quot;</p></body></html>';
      final plain = WebSearchTool.htmlToPlainText(html);
      expect(plain, contains('Hello & Welcome'));
      expect(plain, contains('Line 1'));
      expect(plain, contains('"ok"'));
      expect(plain, isNot(contains('alert')));
      expect(plain, isNot(contains('color:red')));
    });

    test('blocks private and loopback addresses', () async {
      for (final url in [
        'http://127.0.0.1:8080/secret',
        'http://localhost/admin',
        'http://192.168.1.1/status',
        'http://10.0.0.1/',
        'file:///etc/passwd',
      ]) {
        final res = await DocHelperTools.execute(
          'fetch_webpage',
          {'url': url},
          allowWebSearch: true,
        );
        expect(res['ok'], isFalse, reason: 'Expected $url to be blocked');
      }
    });
  });

  group('Rust engine tool execution', () {
    test(
      'word_edit creates, reads, replaces, searches, and saves .docx',
      () async {
        final created = await DocHelperTools.execute('word_edit', {
          'action': 'create',
          'output_name': 'ai_letter',
          'paragraphs': ['Monthly Report', 'Prepared by Acme Corp in 2025.'],
        });
        expect(created['ok'], isTrue);
        final path = created['saved_path'] as String;
        expect(await File(path).exists(), isTrue);

        final replaced = await DocHelperTools.execute('word_edit', {
          'action': 'replace_all',
          'path': path,
          'find': '2025',
          'replace': '2026',
        }, confirmEdit: (_) async => true);
        expect(replaced['ok'], isTrue);
        expect(replaced['replacements'], 1);

        final read = await DocHelperTools.execute('read_document', {'path': path});
        expect(read['ok'], isTrue);
        expect(read['kind'], 'word');
        final paras = (read['paragraphs'] as List).cast<Map<String, dynamic>>();
        expect(paras.map((p) => p['text']).join('\n'), contains('2026'));

        final found = await DocHelperTools.execute('search_document', {
          'path': path,
          'query': 'Acme',
        });
        expect(found['ok'], isTrue);
        expect(found['count'], 1);
      },
      skip: !WordCore.isAvailable,
    );

    test(
      'sheet_edit creates workbook with formulas, recalculates, and reads back',
      () async {
        final created = await DocHelperTools.execute('sheet_edit', {
          'action': 'create',
          'output_name': 'ai_budget',
          'name': 'Nov',
          'cells': [
            {'ref': 'A1', 'value': 'Item'},
            {'ref': 'B1', 'value': 'Cost'},
            {'ref': 'A2', 'value': 'Rice'},
            {'ref': 'B2', 'value': '1200'},
            {'ref': 'A3', 'value': 'Oil'},
            {'ref': 'B3', 'value': '800'},
            {'ref': 'A4', 'value': 'Total'},
            {'ref': 'B4', 'value': '=SUM(B2:B3)'},
          ],
        });
        expect(created['ok'], isTrue);
        expect((created['computed'] as Map)['B4'], '2000');

        final path = created['saved_path'] as String;
        final updated = await DocHelperTools.execute('sheet_edit', {
          'action': 'set_cells',
          'path': path,
          'cells': [
            {'ref': 'B3', 'value': '1000'},
          ],
        }, confirmEdit: (_) async => true);
        expect(updated['ok'], isTrue);

        final read = await DocHelperTools.execute('read_document', {'path': path});
        expect(read['ok'], isTrue);
        expect(read['rows'].toString(), contains('B4: 2200'));
      },
      skip: !SheetCore.isAvailable,
    );

    test(
      'slide_edit creates deck, adds slide, sets notes, and reads back',
      () async {
        final created = await DocHelperTools.execute('slide_edit', {
          'action': 'create',
          'output_name': 'ai_deck',
          'slides': [
            {'title': 'Welcome', 'body': 'DocHelper AI', 'notes': 'Intro note'},
          ],
        });
        expect(created['ok'], isTrue);
        final path = created['saved_path'] as String;

        final added = await DocHelperTools.execute('slide_edit', {
          'action': 'add_slide',
          'path': path,
          'title': 'Summary',
          'text': 'Key points',
        }, confirmEdit: (_) async => true);
        expect(added['ok'], isTrue);

        final read = await DocHelperTools.execute('read_document', {'path': path});
        expect(read['ok'], isTrue);
        expect(read['slide_count'], 2);
      },
      skip: !SlideCore.isAvailable,
    );

    test(
      'text_edit creates, formats JSON, replaces, and reads back',
      () async {
        final created = await DocHelperTools.execute('text_edit', {
          'action': 'create',
          'output_name': 'settings.json',
          'text': '{"app":"DocHelper","ver":5}',
        });
        expect(created['ok'], isTrue);
        final path = created['saved_path'] as String;

        final formatted = await DocHelperTools.execute('text_edit', {
          'action': 'format_json',
          'path': path,
          'indent': 2,
        }, confirmEdit: (_) async => true);
        expect(formatted['ok'], isTrue);

        final read = await DocHelperTools.execute('read_document', {'path': path});
        expect(read['ok'], isTrue);
        expect(read['text'], contains('\n  "app": "DocHelper"'));
      },
      skip: !TextCore.isAvailable,
    );

    test(
      'archive_edit creates ZIP, lists entries, and extracts',
      () async {
        final sample = File('${tempDir.path}/hello.txt');
        await sample.writeAsString('Hello from DocHelper AI');

        final zipped = await DocHelperTools.execute('archive_edit', {
          'action': 'create_zip',
          'paths': [sample.path],
          'output_name': 'ai_bundle',
        });
        expect(zipped['ok'], isTrue);
        final zipPath = zipped['saved_path'] as String;

        final listed = await DocHelperTools.execute('read_document', {'path': zipPath});
        expect(listed['ok'], isTrue);
        expect(listed['entry_count'], 1);

        final extracted = await DocHelperTools.execute('archive_edit', {
          'action': 'extract_all',
          'path': zipPath,
          'output_name': 'ai_unpacked',
        });
        expect(extracted['ok'], isTrue);
        expect(extracted['written_count'], 1);
      },
      skip: !ArchiveCore.isAvailable,
    );
  });

  group('AI UI screens', () {
    Widget wrap(Widget child) => ChangeNotifierProvider(
      create: (_) => ThemeProvider(),
      child: MaterialApp(home: child),
    );

    testWidgets('AiScreen opens in Assistant mode with Web Search toggle', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const AiScreen()));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('DocHelper AI'), findsOneWidget);
      expect(find.byIcon(Icons.public_off_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.public_off_rounded));
      await tester.pump();
      expect(find.byIcon(Icons.public_rounded), findsOneWidget);
    });

    testWidgets('AiModelsScreen offers DocHelper Gemma 4 E2B, URL download, and .litertlm import', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const AiModelsScreen()));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('DocHelper Gemma 4 E2B (Recommended)'), findsOneWidget);
      expect(find.text('Download DocHelper Gemma 4 E2B'), findsOneWidget);
      // The stock model from Hugging Face is no longer offered.
      expect(find.text('Download Base Gemma 4 E2B'), findsNothing);
      expect(find.textContaining('Hugging Face'), findsNothing);
      expect(AiRuntime.liteRtLm.extensions, contains('litertlm'));

      // Verify URL download button (below fold in default viewport) & dialog.
      await tester.scrollUntilVisible(
        find.text('Download .litertlm from URL'),
        200,
      );
      await tester.ensureVisible(find.text('Download .litertlm from URL'));
      await tester.pumpAndSettle();
      expect(find.text('Download .litertlm from URL'), findsOneWidget);
      await tester.tap(find.text('Download .litertlm from URL'));
      await tester.pumpAndSettle();
      expect(find.text('Download .litertlm from URL'), findsWidgets);
      expect(find.text('Model URL'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
  });

  group('Firebase Storage catalog, SHA-256 & model store', () {
    test('Sha256Digest matches standard NIST test vectors and hashes files', () async {
      expect(
        Sha256Digest.hashBytes(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        Sha256Digest.hashBytes(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        Sha256Digest.hashBytes(
          utf8.encode('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );

      final f = File('${tempDir.path}/sample.bin');
      await f.writeAsBytes(utf8.encode('abc'));
      expect(
        await Sha256Digest.hashFile(f.path),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('DocHelperAiCatalog parses Firebase Storage manifest and filenames', () {
      const firebaseUrl =
          'https://firebasestorage.googleapis.com/v0/b/dochelper-prod.firebasestorage.app/'
          'o/ai_models%2Fdochelper-gemma4-e2b-v1.litertlm?alt=media&token=12345';
      expect(
        DocHelperAiCatalog.filenameFromUrl(firebaseUrl),
        'dochelper-gemma4-e2b-v1.litertlm',
      );

      final manifest = DocHelperAiCatalog.parseManifestJson(jsonEncode({
        'schema': 'dochelper.ai.manifest.v1',
        'model_id': 'litertlm.dochelper-gemma-4-e2b',
        'name': 'DocHelper Gemma 4 E2B',
        'version': '1.0.0',
        'filename': 'dochelper-gemma4-e2b-v1.litertlm',
        'quantization': 'INT4 QAT (dynamic_wi4_afp32)',
        'context_tokens': 4096,
        'vision_enabled': false,
        'size_bytes': 2590000000,
        'sha256':
            'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        'download_url': firebaseUrl,
      }));
      expect(manifest.modelId, DocHelperAiCatalog.customModelId);
      expect(manifest.version, '1.0.0');
      expect(manifest.sizeBytes, 2590000000);
      expect(manifest.hasDownloadUrl, isTrue);

      // When download_url is empty inside a Firebase Storage manifest, derive
      // the sibling .litertlm URL automatically from the same bucket folder.
      final derived = DocHelperAiCatalog.parseManifestJson(
        jsonEncode({
          'schema': 'dochelper.ai.manifest.v1',
          'filename': 'dochelper-gemma4-e2b-v2.litertlm',
          'size_bytes': 2643034112,
          'download_url': '',
        }),
        manifestSourceUrl: DocHelperAiCatalog.manifestUrl,
      );
      expect(
        derived.downloadUrl,
        'https://firebasestorage.googleapis.com/v0/b/pdfhelper.firebasestorage.app/'
        'o/ai_models%2Fdochelper-gemma4-e2b-v2.litertlm?alt=media',
      );
      expect(DocHelperAiCatalog.isFirebaseHostingConfigured, isTrue);

      // Reject insecure HTTP or path traversal in manifest.
      expect(
        () => DocHelperAiCatalog.parseManifestJson(jsonEncode({
          'schema': 'dochelper.ai.manifest.v1',
          'filename': '../evil.litertlm',
          'download_url': firebaseUrl,
        })),
        throwsA(isA<AiException>()),
      );
      expect(
        () => DocHelperAiCatalog.parseManifestJson(jsonEncode({
          'schema': 'dochelper.ai.manifest.v1',
          'filename': 'dochelper-gemma4-e2b-v1.litertlm',
          'download_url': 'http://insecure.example.com/model.litertlm',
        })),
        throwsA(isA<AiException>()),
      );
    });

    test('AiModelStore rejects invalid .litertlm headers and streams valid imports', () async {
      final junk = File('${tempDir.path}/bad_model.litertlm');
      await junk.writeAsString('not a valid litertlm container');
      await expectLater(
        AiModelStore.instance.import(junk.path),
        throwsA(isA<AiException>()),
      );

      // With validation overridden for synthetic test payload, verify streaming
      // chunked copy, progress reporting, listing, and deletion.
      LiteRtGemmaRuntime.skipBundleValidationForTesting = true;
      final synthetic = File('${tempDir.path}/dochelper-gemma4-e2b-v1.litertlm');
      await synthetic.writeAsBytes(List<int>.filled(4096, 42));
      final progress = <int>[];
      final imported = await AiModelStore.instance.import(
        synthetic.path,
        onProgress: progress.add,
      );
      expect(progress, isNotEmpty);
      expect(progress.last, 100);
      expect(imported.sourceLabel, 'DocHelper Fine-tuned');
      expect(imported.sizeBytes, 4096);
      expect(await File('${imported.filePath}.part').exists(), isFalse);

      final listed = await AiModelStore.instance.list();
      expect(listed.any((m) => m.id == imported.id), isTrue);

      await AiModelStore.instance.delete(imported);
      expect(await File(imported.filePath!).exists(), isFalse);
    });

    test(
      'exported .litertlm bundle passes native header check and manifest SHA-256',
      () async {
        final bundlePath = Platform.environment['DOCHELPER_VERIFY_BUNDLE_PATH']!;
        final manifestPath =
            Platform.environment['DOCHELPER_VERIFY_MANIFEST_PATH']!;
        final check = await LiteRtGemmaRuntime.validateBundleFile(bundlePath);
        expect(check.fileLength, greaterThan(100 * 1024 * 1024));
        expect(check.isCompiledForNpu, isFalse);

        final raw = jsonDecode(await File(manifestPath).readAsString())
            as Map<String, dynamic>;
        expect(raw['size_bytes'], check.fileLength);
        final actualSha = await Sha256Digest.hashFile(bundlePath);
        expect(actualSha, raw['sha256']);

        // Confirm Firebase manifest parser accepts it once download_url is populated.
        raw['download_url'] =
            'https://firebasestorage.googleapis.com/v0/b/dochelper.firebasestorage.app/'
            'o/ai_models%2Fdochelper-gemma4-e2b-v1.litertlm?alt=media&token=test';
        final release = DocHelperAiCatalog.parseManifestJson(jsonEncode(raw));
        expect(release.sha256, actualSha);
        expect(release.sizeBytes, check.fileLength);
      },
      skip: Platform.environment['DOCHELPER_VERIFY_BUNDLE_PATH'] == null,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
