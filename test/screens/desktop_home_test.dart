import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:pdfhelper/main.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/services/desktop_files.dart';
import 'package:pdfhelper/services/document_save_service.dart';
import 'package:pdfhelper/services/public_pdf_save_service.dart';
import 'package:pdfhelper/services/recent_files_service.dart';
import 'package:pdfhelper/widgets/word/para_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_path_provider.dart';
import '../support/store_zip.dart';

class _Panel extends FileSelectorPlatform {
  String? openPath, savePath, folderPath;

  @override
  Future<String?> getDirectoryPathWithOptions(
    FileDialogOptions options,
  ) async => folderPath;

  int opens = 0;
  final suggestions = <String?>[];
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    return openPath == null ? null : XFile(openPath!);
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    suggestions.add(options.suggestedName);
    return savePath == null ? null : FileSaveLocation(savePath!);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late DesktopFiles files;
  late _Panel panel;
  setUp(() {
    root = Directory.systemTemp.createTempSync('desktop_files_');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    RecentFilesService.resetCacheForTesting();
    panel = _Panel();
    files = DesktopFiles(selector: panel);
    DesktopFiles.active = files;
  });
  tearDown(() {
    DesktopFiles.active = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  Future<void> launch(
    WidgetTester tester, {
    List<String> paths = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1220, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(DocHelperApp(desktop: files, arguments: paths));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> shortcut(WidgetTester tester, LogicalKeyboardKey key) async {
    final modifier = Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
  }

  Future<void> until(WidgetTester tester, bool Function() condition) async {
    for (var n = 0; n < 120 && !condition(); n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(condition(), isTrue);
  }

  test('file launches accept paths and local file URLs only', () {
    final file = File('${root.path}/Résumé #1.key');
    expect(DesktopFiles.localPath(file.uri.toString()), file.path);
    expect(
      DesktopFiles.localPath('one two.xlsx'),
      File('one two.xlsx').absolute.path,
    );
    expect(
      DesktopFiles.localPath(r'C:\Users\Office files\report.docx'),
      r'C:\Users\Office files\report.docx',
    );
    for (final other in [
      '',
      '--verbose',
      'file://another/home/a',
      'file:////remote/test.txt',
      r'\\server\share\test.xlsx',
      '//server/share/test.xlsx',
      'https://example.org/a',
      'data:text/plain,x',
      'file:///tmp/b%00c',
    ]) {
      expect(DesktopFiles.localPath(other), isNull);
    }
  });

  test(
    'new files and converted copies never overwrite an existing destination',
    () async {
      final original = File('${root.path}/Budget.numbers')
        ..writeAsStringSync('original');
      final existing = File('${root.path}/Budget.xlsx')
        ..writeAsStringSync('keep me');
      expect(
        await DocumentSaveService.editorTarget(
          original.path,
          convertTo: 'xlsx',
        ),
        isNull,
      );
      expect(panel.suggestions, ['Budget.xlsx']);
      panel.savePath = existing.path;
      await expectLater(
        files.newPath('Budget.xlsx'),
        throwsA(isA<DesktopSaveException>()),
      );
      panel.savePath = original.path;
      await expectLater(
        files.newPath('Budget.xlsx'),
        throwsA(isA<DesktopSaveException>()),
      );
      panel.savePath = '${root.path}/Converted';
      expect(
        await files.editTarget(original.path, convertTo: 'xlsx'),
        '${root.path}/Converted.xlsx',
      );
      expect(await files.editTarget(existing.path), existing.path);
      expect(original.readAsStringSync(), 'original');
      expect(existing.readAsStringSync(), 'keep me');
    },
  );

  test(
    'desktop PDF export copies the bytes and records the chosen location',
    () async {
      final source = File('${root.path}/input.pdf')
        ..writeAsStringSync('%PDF-1.7');
      final saved = File('${root.path}/saved.pdf');
      panel.savePath = saved.path;
      await PublicPdfSaveService.save(
        sourcePath: source.path,
        displayName: 'input.pdf',
        location: 'Downloads',
      );
      expect(saved.readAsBytesSync(), source.readAsBytesSync());
      expect(await RecentFilesService.recents(), [saved.path]);
      await expectLater(
        DesktopFiles.copyNew(source.path, saved.path),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'PDF previews and split batches use the selected destinations',
    () async {
      final first = File('${root.path}/a.pdf')..writeAsStringSync('first');
      final second = File('${root.path}/b.pdf')..writeAsStringSync('second');
      final cache = await DesktopFiles.workingDirectory();
      expect(cache.path, '${root.path}/cache/PdfTools');
      expect(cache.existsSync(), isTrue);
      final settings = ThemeProvider();
      expect(settings.autoSave, isFalse);
      panel.savePath = '${root.path}/Selected.pdf';
      expect(
        await settings.saveFile(first.path, 'merged', fileName: 'Invoice'),
        panel.savePath,
      );
      expect(panel.suggestions, ['Invoice.pdf']);
      expect(await files.exportPdfs([first.path, second.path]), isEmpty);
      panel.folderPath = root.path;
      final outputs = await files.exportPdfs([first.path, second.path]);
      expect(outputs, ['${root.path}/a (2).pdf', '${root.path}/b (2).pdf']);
      expect(File(outputs.first).readAsStringSync(), 'first');
      expect(File(outputs.last).readAsStringSync(), 'second');
      expect(first.readAsStringSync(), 'first');
      expect(second.readAsStringSync(), 'second');
    },
  );

  testWidgets(
    'desktop search, stars, keyboard open and responsive navigation',
    (tester) async {
      final path = '${root.path}/Report.xlsx';
      await tester.runAsync(() => RecentFilesService.markOpened(path));
      await launch(tester);
      expect(find.text('Report.xlsx'), findsOneWidget);
      await shortcut(tester, LogicalKeyboardKey.keyO);
      expect(panel.opens, 1);
      await tester.tap(find.byTooltip('Star'));
      await until(tester, () => find.byTooltip('Unstar').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Starred'));
      await tester.pumpAndSettle();
      expect(find.text('Report.xlsx'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'other');
      await tester.pump();
      expect(find.text('No matching files'), findsOneWidget);
      await tester.tap(find.text('Recent'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(360, 690);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Open file'), findsOneWidget);
      expect(find.text('Spreadsheet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an unsaved letter survives a close request and saves to its selected name',
    (tester) async {
      await launch(tester);
      await tester.tap(find.text('Document'));
      await until(
        tester,
        () => find.text('Untitled.docx').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      final editor =
          tester.widget<TextField>(find.byType(TextField)).controller!
              as ParaController;
      editor.insertText('Meeting notes');
      await tester.pump();
      expect(
        await tester.binding.handleRequestAppExit(),
        AppExitResponse.cancel,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      final dest = File('${root.path}/Minutes.docx');
      panel.savePath = dest.path;
      await shortcut(tester, LogicalKeyboardKey.keyS);
      await until(
        tester,
        () => find.text('Minutes.docx').evaluate().isNotEmpty,
      );
      expect(panel.suggestions, ['Untitled.docx']);
      final opened = await tester.runAsync(() => WordCore.open(dest.path));
      expect((opened!.blocks(0, 1).first as ParaBlock).text, 'Meeting notes');
      opened.close();
      await shortcut(tester, LogicalKeyboardKey.keyS);
      await tester.pumpAndSettle();
      expect(panel.suggestions, hasLength(1));
      await shortcut(tester, LogicalKeyboardKey.keyW);
      await until(tester, () => find.text('Create').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text('Minutes.docx'), findsOneWidget);
    },
    skip: !WordCore.isAvailable,
  );

  testWidgets(
    'open on launch, cancel conversion, save by keyboard and reopen the XLSX',
    (tester) async {
      final src = File('${root.path}/Fares.numbers');
      final before = storeZip({
        'index.xml':
            '<document><workspace-array><workspace workspace-name="Trip"><page-info>'
            '<tabular-model name="Fares"><grid numrows="2" numcols="2"><datasource>'
            '<du ct="0" du="129600"/></datasource></grid></tabular-model></page-info>'
            '</workspace></workspace-array></document>',
      });
      src.writeAsBytesSync(before);
      await launch(tester, paths: [src.uri.toString()]);
      await until(tester, () => find.text('NUMBERS').evaluate().isNotEmpty);
      await shortcut(tester, LogicalKeyboardKey.keyS);
      await until(tester, () => panel.suggestions.isNotEmpty);
      expect(panel.suggestions, ['Fares.xlsx']);
      expect(src.readAsBytesSync(), before);
      final dest = File('${root.path}/Travel.xlsx');
      panel.savePath = dest.path;
      await tester.pumpAndSettle();
      await shortcut(tester, LogicalKeyboardKey.keyS);
      await until(tester, () => find.text('XLSX').evaluate().isNotEmpty);
      expect(src.readAsBytesSync(), before);
      final opened = await tester.runAsync(() => SheetCore.open(dest.path));
      expect(opened!.cell(0, 0, 0).text, '36:00:00');
      opened.close();
      await shortcut(tester, LogicalKeyboardKey.keyW);
      await until(tester, () => find.text('Create').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text('Travel.xlsx'), findsOneWidget);
    },
    skip: !SheetCore.isAvailable,
  );
}
