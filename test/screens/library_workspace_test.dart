import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:flutter/material.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:pdfhelper/models/doc_kind.dart';
import 'package:pdfhelper/models/office_template.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/library_screen.dart';
import 'package:pdfhelper/screens/document_editor_screen.dart';
import 'package:pdfhelper/services/document_router.dart';
import 'package:pdfhelper/services/library_service.dart';
import 'package:pdfhelper/services/recent_files_service.dart';
import 'package:pdfhelper/widgets/library_workspace.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_path_provider.dart';

final class _Picked extends PlatformFile {
  _Picked(this.file, this.reportedSize);

  final int? reportedSize;

  final File file;

  @override
  String get name => file.uri.pathSegments.last;

  @override
  Uri get uri => Uri.parse('content://test-provider/selected');

  @override
  XFile get xFile => XFile(file.path);

  @override
  int? lengthSync() => reportedSize ?? file.lengthSync();

  @override
  Future<int?> length() => file.length();

  @override
  Future<Uint8List> readAsBytes() => throw StateError('Use the stream');

  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

/// Picks [file] whatever is asked for, and records what was asked.
class _FakePicker extends FilePickerPlatform {
  File? file;
  int? reportedSize;
  final types = <FileType>[];

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    types.add(type);
    final picked = file;
    return picked == null ? null : _Picked(picked, reportedSize);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('office_test_');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    LibraryService.resetForTesting();
    RecentFilesService.resetCacheForTesting();
  });
  tearDown(() {
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  test('all new formats can be found, shared and routed', () async {
    for (final group in {
      DocKind.slides: [...DocKind.importedPageExtensions.where((x) => x != 'key')],
      DocKind.word: [
        'epub', 'fb2', 'wri', 'sxw', 'abw', 'wp', 'wp5', 'wp6', 'wpd',
        'pages', 'wps', 'wpt', 'hwp', 'hwpx',
      ],
      DocKind.sheet: ['numbers', 'xlsb', 'sxc', 'wk1', 'wks', 'dbf', 'sylk', 'slk', 'dif'],
    }.entries) {
      for (final ext in group.value) {
        final name = 'Report.${ext.toUpperCase()}';
        expect(DocKind.importExtensions, contains(ext));
        expect(DocKind.mimeTypeOf(name), isNot('application/octet-stream'));
        expect(DocKind.isListed(name), isTrue);
        expect(await DocumentRouter.resolveKind(name), group.key);
        expect(DocumentRouter.screenFor(name), isNotNull);
        expect(formatNote(name), isNotNull);
      }
    }
  });
  test('only ZIP packages open as Keynote files', () async {
    final file = File('${root.path}/Slides.key')..writeAsStringSync('private');
    expect(DocKind.isListed(file.path), isFalse);
    expect(await DocumentRouter.resolveKind(file.path), isNull);
    file.writeAsBytesSync([0x50, 0x4b, 3, 4]);
    expect(await DocumentRouter.resolveKind(file.path), DocKind.slides);
    expect(formatNote(file.path), contains('ODP'));
  });
  test('office stream names in unnamed compound attachments', () {
    for (final entry in {
      'WordDocument': DocKind.word,
      'MN0': DocKind.word,
      'Book': DocKind.sheet,
      'PowerPoint Document': DocKind.slides,
    }.entries) {
      final header = List<int>.filled(640, 0)
        ..setAll(0, [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]);
      header.setAll(512, [
        for (final n in entry.key.codeUnits) ...[n, 0],
      ]);
      header[576] = 2 * (entry.key.length + 1);
      header[578] = 2;
      expect(DocKind.sniff(header), entry.value);
      header[578] = 0;
      expect(DocKind.sniff(header), isNull);
    }
  });

  for (final t in OfficeTemplate.values) {
    test(
      '${t.label} saves and reopens in its own engine',
      () async {
        final path = '${root.path}/out.${t.extension}';
        switch (t.kind) {
          case DocKind.word:
            final doc = WordCore.create();
            try {
              t.populateWord(doc);
              await doc.save(path);
            } finally {
              doc.close();
            }
            final copy = await WordCore.open(path);
            try {
              expect(
                await copy.plainTextAsync(),
                contains(
                  t == OfficeTemplate.letter
                      ? 'Yours sincerely'
                      : 'Action items',
                ),
              );
            } finally {
              copy.close();
            }
          case DocKind.sheet:
            final book = SheetCore.create();
            try {
              t.populateSheet(book);
              book.setCell(0, 3, 1, '10');
              book.setCell(0, 3, 2, '4');
              book.recalculate();
              await book.save(path, SheetFormat.xlsx);
            } finally {
              book.close();
            }
            final copy = await SheetCore.open(path);
            try {
              final header = copy.cell(0, 2, 0).style;
              expect(copy.styles([header])[header]!.bold, isTrue);
              expect(
                copy.cell(0, 9, 3).text,
                t == OfficeTemplate.invoice ? '40.00' : '6.00',
              );
            } finally {
              copy.close();
            }
          case DocKind.slides:
            final deck = SlideCore.create();
            try {
              t.populateSlides(deck);
              await deck.save(path);
            } finally {
              deck.close();
            }
            final copy = await SlideCore.open(path);
            try {
              expect((await copy.infoAsync()).slideCount, 4);
              expect(await copy.notesAsync(3), isNotEmpty);
              final title = copy
                  .scene(0)
                  .items
                  .expand((item) => item.text?.paras ?? const <SlidePara>[])
                  .expand((para) => para.runs)
                  .firstWhere((run) => run.text == t.label);
              expect(title.bold, isTrue);
              expect(title.size, 34);
            } finally {
              copy.close();
            }
          default:
            fail('No editor');
        }
      },
      skip:
          !WordCore.isAvailable ||
          !SheetCore.isAvailable ||
          !SlideCore.isAvailable,
    );
  }

  Widget app(Widget home, {double scale = 1}) => ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    child: MaterialApp(
      home: home,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
    ),
  );

  testWidgets(
    'Open file streams provider data and preserves an existing copy',
    (tester) async {
      final original = File('${root.path}/documents/Book.fb2')
        ..createSync(recursive: true)
        ..writeAsStringSync('First copy');
      final picked = File('${root.path}/Book.fb2')
        ..writeAsStringSync(
          '<FictionBook><body><p>Cloud document</p></body></FictionBook>',
        );
      final previous = FilePickerPlatform.instance;
      final picker = _FakePicker()..file = picked;
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = previous);
      await tester.pumpWidget(app(const LibraryScreen()));
      await tester.pump();
      await tester.tap(find.text('Open file'));
      final text = find.textContaining('Cloud document', findRichText: true);
      for (var i = 0; i < 150 && text.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(picker.types, [FileType.any]);
      expect(text, findsWidgets);
      final document = tester.widget<DocumentEditorScreen>(
        find.byType(DocumentEditorScreen),
      );
      expect(document.path, '${root.path}/documents/Book (1).fb2');
      expect(original.readAsStringSync(), 'First copy');
      expect(File(document.path).readAsStringSync(), picked.readAsStringSync());
      expect(
        Directory(
          '${root.path}/temporary',
        ).listSync().where((e) => e.path.contains('picked_')),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
    skip: !WordCore.isAvailable,
  );

  for (final (size, message) in [
    (64, 'incomplete file'),
    (513 * 1024 * 1024, '512 MB import limit'),
  ]) {
    testWidgets('Open file rejects a provider reporting $size bytes', (
      tester,
    ) async {
      final picked = File('${root.path}/Book.fb2')..writeAsStringSync('<body>');
      final previous = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _FakePicker()
        ..file = picked
        ..reportedSize = size;
      addTearDown(() => FilePickerPlatform.instance = previous);
      await tester.pumpWidget(app(const LibraryScreen()));
      await tester.pump();
      await tester.tap(find.text('Open file'));
      final error = find.textContaining(message);
      for (var i = 0; i < 100 && error.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(error, findsOneWidget);
      expect(File('${root.path}/documents/Book.fb2').existsSync(), isFalse);
      expect(picked.readAsStringSync(), '<body>');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  testWidgets('format search and no-match guidance', (tester) async {
    await tester.pumpWidget(app(const FormatGuide()));
    await tester.enterText(find.byType(TextField), '.DBF');
    await tester.pump();
    expect(find.textContaining('Lotus 1-2-3'), findsOneWidget);
    expect(find.textContaining('memo fields'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'epub');
    await tester.pump();
    expect(find.textContaining('FictionBook'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'no_match');
    await tester.pump();
    expect(find.textContaining('No matching'), findsOneWidget);
  });
  testWidgets('narrow phones and large type keep file actions reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final scale in [1.0, 1.8]) {
      await tester.pumpWidget(app(const TemplateGallery(), scale: scale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(app(const FormatGuide(), scale: scale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets('open templates from Files and return to the name dialog', (
    tester,
  ) async {
    await tester.pumpWidget(app(const LibraryScreen()));
    for (var i = 0; i < 25; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.tap(find.text('Templates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invoice'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Name your spreadsheet'), findsOneWidget);
    expect(find.text('Invoice'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
