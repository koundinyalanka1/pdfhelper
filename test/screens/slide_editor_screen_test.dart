import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/slide_editor_screen.dart';
import 'package:pdfhelper/screens/slide_show_screen.dart';
import 'package:pdfhelper/services/document_save_service.dart';
import 'package:pdfhelper/services/draft_service.dart';
import 'package:pdfhelper/services/editor_draft.dart';
import 'package:pdfhelper/services/recent_files_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chart_fixtures.dart';
import '../support/fake_path_provider.dart';
import '../support/store_zip.dart';

/// The slides screen, driven through the real presentation engine:
///   eval "$(bash scripts/build_libs.sh env)"
///   flutter test test/screens/slide_editor_screen_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_slide_editor');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    // A save records the file in Recent; a record left waiting by an
    // earlier test would hold this test's saves up behind it.
    RecentFilesService.resetCacheForTesting();
    DocumentSaveService.publishOverride = false;
    EditorDraft.serviceOverride = DraftService(
      directory: Directory('${root.path}/Drafts'),
    );
  });

  tearDown(() {
    EditorDraft.serviceOverride = null;
    DocumentSaveService.publishOverride = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  Widget app(Widget home) => ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    child: MaterialApp(home: home),
  );

  Future<void> flush(WidgetTester tester, {int rounds = 12}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Let sheets and routes finish animating, and let the slides an edit
  /// touched come back from the engine's isolate (`sceneAsync`).
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Tap the slide at a fraction of its width and height.
  Future<void> tapSlide(WidgetTester tester, double fx, double fy) async {
    final stage = find.byKey(const Key('slide-stage'));
    final box = tester.getRect(stage);
    await tester.tapAt(
      Offset(box.left + box.width * fx, box.top + box.height * fy),
    );
    await settle(tester);
  }

  /// Flushes until [finder] finds something: for steps that wait on the
  /// engine and the file system, which take longer on a busy machine.
  Future<void> until(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
  }) async {
    for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
      await flush(tester, rounds: 1);
    }
  }

  final available = SlideCore.isAvailable;

  Future<String> makeDeck() async {
    final path = '${root.path}/talk.pptx';
    final deck = SlideCore.create();
    final title = deck
        .scene(0)
        .items
        .firstWhere((i) => i.placeholder == 'ctrTitle');
    deck.setText(0, title.id, ['Garden club']);
    deck.addSlide(after: 0);
    deck.setNotes(0, 'Welcome everyone');
    await deck.save(path);
    deck.close();
    return path;
  }

  testWidgets('says why when the file cannot be opened', (tester) async {
    await tester.pumpWidget(
      app(SlideEditorScreen(path: '${root.path}/missing.pptx')),
    );
    await flush(tester);
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
  }, skip: !available);

  testWidgets('types a title into a new presentation and saves it', (
    tester,
  ) async {
    final path = '${root.path}/new.pptx';
    await tester.pumpWidget(app(SlideEditorScreen(path: path, isNew: true)));
    await flush(tester);
    expect(find.text('PPTX · 1 slide'), findsOneWidget);

    // One tap on the empty title placeholder opens its text.
    await tapSlide(tester, 0.5, 0.34);
    expect(find.text('Title'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Family trip');
    await tester.tap(find.widgetWithText(TextButton, 'Done'));
    await settle(tester);
    expect(find.text('PPTX · 1 slide · Edited'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await flush(tester);
    final deck = await tester.runAsync(() => SlideCore.open(path));
    final title = deck!
        .scene(0)
        .items
        .firstWhere((i) => i.placeholder == 'ctrTitle');
    expect(title.text!.paragraphs, ['Family trip']);
    deck.close();
  }, skip: !available);

  testWidgets('adds a slide from a layout, then undoes it', (tester) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('PPTX · 2 slides'), findsOneWidget);

    await tester.tap(find.text('New slide'));
    await settle(tester);
    await tester.tap(find.text('Section Header'));
    await settle(tester);
    expect(find.text('PPTX · 3 slides · Edited'), findsOneWidget);

    await tester.tap(find.byTooltip('Undo'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('PPTX · 2 slides'), findsOneWidget);
  }, skip: !available);

  testWidgets('an added slide is kept for recovery and restored', (
    tester,
  ) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    await tester.tap(find.text('New slide'));
    await settle(tester);
    await tester.tap(find.text('Section Header'));
    await settle(tester);
    expect(find.text('PPTX · 3 slides · Edited'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await flush(tester, rounds: 30);

    await tester.pumpWidget(const SizedBox());
    await flush(tester, rounds: 4);
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await until(tester, find.text('Restore unsaved changes?'));
    await tester.tap(find.text('Restore'));
    await until(tester, find.text('PPTX · 3 slides · Edited'));
    expect(find.text('PPTX · 3 slides · Edited'), findsOneWidget);
  }, skip: !available);

  testWidgets('adds a shape, selects it and deletes it', (tester) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);

    await tester.tap(find.text('Shape'));
    await settle(tester);
    await tester.tap(find.text('Oval'));
    await settle(tester);
    // The new shape is selected: its tools show.
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Bold'), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Picture'), findsOneWidget);
    expect(find.text('PPTX · 2 slides · Edited'), findsOneWidget);
  }, skip: !available);

  testWidgets('shows and edits speaker notes', (tester) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('Welcome everyone'), findsOneWidget);

    await tester.tap(find.text('Welcome everyone'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Welcome, friends');
    await tester.tap(find.widgetWithText(TextButton, 'Done'));
    await settle(tester);
    expect(find.text('Welcome, friends'), findsOneWidget);
  }, skip: !available);

  testWidgets('duplicates and hides a slide from its menu', (tester) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);

    await tester.tap(find.text('Slide'));
    await settle(tester);
    await tester.tap(find.text('Duplicate'));
    await settle(tester);
    expect(find.text('PPTX · 3 slides · Edited'), findsOneWidget);

    await tester.tap(find.text('Slide'));
    await settle(tester);
    await tester.tap(find.text('Hide in slide show'));
    await settle(tester);
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
  }, skip: !available);

  testWidgets('edit and save a PowerPoint chart from the slide canvas', (tester) async {
    final file = File('${root.path}/chart.pptx')..writeAsBytesSync(storeZip(chartDeck()));
    await tester.pumpWidget(app(SlideEditorScreen(path: file.path)));
    await flush(tester);
    await tapSlide(tester, .5, .5);
    await tester.tap(find.text('Edit chart'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Chart title'), 'January costs');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await flush(tester);
    final copy = (await tester.runAsync(() => SlideCore.open(file.path)))!;
    expect(copy.scene(0).items.single.chart!['title'], 'January costs');
    expect(copy.scene(0).steps, 2);
    copy.close();
  }, skip: !available);

  testWidgets('presents the deck and comes back', (tester) async {
    final path = (await tester.runAsync(makeDeck))!;
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);

    await tester.tap(find.byTooltip('Present'));
    await settle(tester);
    expect(find.byType(SlideShowScreen), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tapAt(const Offset(700, 300));
    await settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byTooltip('End show'));
    await settle(tester);
    expect(find.byType(SlideShowScreen), findsNothing);
  }, skip: !available);

  testWidgets('a PowerPoint 97-2003 deck is shown and saved as a new .pptx', (
    tester,
  ) async {
    final path = '${root.path}/talk.ppt';
    File('test/fixtures/talk.ppt').copySync(path);
    final original = File(path).readAsBytesSync();
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('PPT · 1 slide'), findsOneWidget);
    expect(
      find.textContaining('will be saved as a PowerPoint presentation (.pptx)'),
      findsOneWidget,
    );

    // Edit the title so there is something to save.
    await tapSlide(tester, 0.5, 0.15);
    await tapSlide(tester, 0.5, 0.15);
    await tester.enterText(find.byType(TextField), 'Annual meeting 2026');
    await tester.tap(find.widgetWithText(TextButton, 'Done'));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await flush(tester);

    final saved = '${root.path}/documents/Edited/talk.pptx';
    expect(File(saved).existsSync(), isTrue);
    final deck = await tester.runAsync(() => SlideCore.open(saved));
    expect(deck!.info().format, 'pptx');
    expect(deck.plainText(), contains('Annual meeting 2026'));
    expect(deck.notes(0), 'Say hello');
    deck.close();
    // The original is left as it was.
    expect(File(path).readAsBytesSync(), original);
  }, skip: !available);

  testWidgets('Keynote saves an editable ODP and keeps the original', (
    tester,
  ) async {
    final file = File('${root.path}/Talk.key');
    final before = storeZip({
      'index.apxl': '<presentation><slide-list><slide><page><drawables>'
          '<shape><text><text-storage><text-body><p>Winter plan</p></text-body>'
          '</text-storage></text></shape></drawables></page></slide>'
          '</slide-list></presentation>',
    });
    file.writeAsBytesSync(before);
    await tester.pumpWidget(app(SlideEditorScreen(path: file.path)));
    await until(tester, find.text('Keynote · 1 slide'));
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    expect(find.text('Browse original package'), findsOneWidget);
    await tester.tap(find.text('Import details'));
    await settle(tester);
    expect(find.text('Keynote import'), findsOneWidget);
    await tester.tap(find.text('Save ODP copy'));
    await tester.pump();
    await until(tester, find.text('ODP · 1 slide'));
    final saved = '${root.path}/documents/Edited/Talk.odp';
    final copy = await tester.runAsync(() => SlideCore.open(saved));
    expect(copy!.plainText(), contains('Winter plan'));
    copy.close();
    expect(file.readAsBytesSync(), before);
  }, skip: !available);

  testWidgets('a Draw file can be converted even without edits', (tester) async {
    final file = File('${root.path}/map.fodg')
      ..writeAsStringSync(
        '<office:document '
        'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
        'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
        'xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
        'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
        'office:mimetype="application/vnd.oasis.opendocument.graphics">'
        '<office:body><office:drawing><draw:page draw:name="Plan">'
        '<draw:frame svg:width="10cm" svg:height="2cm">'
        '<draw:text-box><text:p>Entrance</text:p></draw:text-box></draw:frame>'
        '</draw:page></office:drawing></office:body></office:document>',
      );
    final original = file.readAsBytesSync();
    await tester.pumpWidget(app(SlideEditorScreen(path: file.path)));
    await flush(tester);
    await until(tester, find.text('FODG · 1 slide'));
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    expect(find.text('Browse original package'), findsNothing);
    await tester.tap(find.text('Import details'));
    await settle(tester);
    expect(find.text('FODG import'), findsOneWidget);
    await tester.tap(find.text('Save ODP copy'));
    await tester.pump();
    await until(tester, find.text('ODP · 1 slide'));
    final saved = '${root.path}/documents/Edited/map.odp';
    final copy = await tester.runAsync(() => SlideCore.open(saved));
    expect(copy!.info().format, 'odp');
    expect(copy.plainText(), contains('Entrance'));
    copy.close();
    expect(file.readAsBytesSync(), original);
  }, skip: !available);

  testWidgets('a flat OpenDocument presentation is saved as a new .odp', (
    tester,
  ) async {
    final path = '${root.path}/club.fodp';
    File(path).writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<office:document '
      'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
      'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
      'xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
      'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
      'office:version="1.3" '
      'office:mimetype="application/vnd.oasis.opendocument.presentation">'
      '<office:body><office:presentation><draw:page draw:name="p1">'
      '<draw:frame svg:x="1cm" svg:y="1cm" svg:width="10cm" svg:height="2cm">'
      '<draw:text-box><text:p>Garden club</text:p></draw:text-box></draw:frame>'
      '</draw:page></office:presentation></office:body></office:document>\n',
    );
    final original = File(path).readAsBytesSync();
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('FODP · 1 slide'), findsOneWidget);
    expect(
      find.textContaining(
        'It will be saved as an OpenDocument presentation (.odp).',
      ),
      findsOneWidget,
    );

    // Save a copy offers the format saving writes.
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Save a copy as…'));
    await settle(tester);
    expect(find.text('OpenDocument presentation (.odp)'), findsOneWidget);
    expect(find.text('OpenDocument presentation (.fodp)'), findsNothing);
    expect(find.textContaining('PowerPoint ('), findsNothing);
    await tester.tapAt(const Offset(400, 20));
    await settle(tester);
    // Let the message go: it covers the tools below the slide.
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);

    await tester.tap(find.text('Slide'));
    await settle(tester);
    await tester.tap(find.text('Duplicate'));
    await settle(tester);
    expect(find.text('FODP · 2 slides · Edited'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pump();
    // The button shows again once the save has finished.
    await until(tester, find.text('Save'));

    final edited = Directory('${root.path}/documents/Edited');
    final saved = '${edited.path}/club.odp';
    expect(
      File(saved).existsSync(),
      isTrue,
      reason: Directory(root.path).listSync(recursive: true).join('\n'),
    );
    final deck = await tester.runAsync(() => SlideCore.open(saved));
    expect(deck!.info().format, 'odp');
    expect(deck.info().writesBack, isTrue);
    expect(deck.info().slideCount, 2);
    expect(deck.plainText(), contains('Garden club'));
    deck.close();
    // The flat original is left exactly as it was.
    expect(File(path).readAsBytesSync(), original);
    expect(find.text('ODP · 2 slides'), findsOneWidget);

    // A second save goes to the same copy.
    await tester.tap(find.text('Slide'));
    await settle(tester);
    await tester.tap(find.text('Duplicate'));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await tester.pump();
    await until(tester, find.text('Save'));
    expect(
      edited.listSync().map((e) => e.uri.pathSegments.last).toList(),
      ['club.odp'],
    );
    final again = await tester.runAsync(() => SlideCore.open(saved));
    expect(again!.info().slideCount, 3);
    again.close();
    expect(File(path).readAsBytesSync(), original);
  }, skip: !available);

  testWidgets('opens an OpenDocument presentation and saves it in place', (
    tester,
  ) async {
    const ns =
        'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
        'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" '
        'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
        'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
        'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
        'xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
        'xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0"';
    final path = '${root.path}/club.odp';
    File(path).writeAsBytesSync(
      storeZip({
        'mimetype': 'application/vnd.oasis.opendocument.presentation',
        'META-INF/manifest.xml':
            '<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.presentation"/></manifest:manifest>',
        'styles.xml':
            '<office:document-styles $ns><office:automatic-styles><style:page-layout style:name="PM1"><style:page-layout-properties fo:page-width="28cm" fo:page-height="15.75cm"/></style:page-layout></office:automatic-styles><office:master-styles><style:master-page style:name="Default" style:page-layout-name="PM1"/></office:master-styles></office:document-styles>',
        'content.xml':
            '<office:document-content $ns><office:body><office:presentation><draw:page draw:name="page1" draw:master-page-name="Default"><draw:frame svg:x="2cm" svg:y="2cm" svg:width="20cm" svg:height="3cm" presentation:class="title"><draw:text-box><text:p>Garden club</text:p></draw:text-box></draw:frame></draw:page></office:presentation></office:body></office:document-content>',
      }),
    );
    await tester.pumpWidget(app(SlideEditorScreen(path: path)));
    await flush(tester);
    expect(find.text('ODP · 1 slide'), findsOneWidget);

    // Select the title, then tap it again to edit it.
    await tapSlide(tester, 0.4, 0.2);
    await tapSlide(tester, 0.4, 0.2);
    await tester.enterText(find.byType(TextField), 'Garden club meeting');
    await tester.tap(find.widgetWithText(TextButton, 'Done'));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await flush(tester);

    final deck = await tester.runAsync(() => SlideCore.open(path));
    expect(deck!.info().format, 'odp');
    expect(deck.plainText(), contains('Garden club meeting'));
    deck.close();
  }, skip: !available);
}
