import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/screens/slide_show_screen.dart';
import 'package:pdfhelper/widgets/office_chart.dart';
import 'package:pdfhelper/widgets/slide/slide_images.dart';
import 'package:pdfhelper/widgets/slide/slide_painter.dart';

import '../support/chart_fixtures.dart';
import '../support/store_zip.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('charts'));
  tearDown(() => root.deleteSync(recursive: true));

  testWidgets(
    'a motion path stays visible and reverses independently of fades',
    (tester) async {
      const scene = SlideScene(
        width: 200,
        height: 100,
        items: [
          SlideItem(
            id: 3,
            kind: SlideItemKind.picture,
            x: 10,
            y: 10,
            w: 20,
            h: 20,
            editable: true,
          ),
        ],
        effects: [
          SlideEffect(
            3,
            1,
            'motion',
            false,
            0,
            400,
            motion: [(0.0, 0.0), (.5, 0.0)],
          ),
          SlideEffect(3, 2, 'fade', true, 0, 400),
        ],
      );
      Future<List<int>> sample(int step, int ms) async {
        final recorder = ui.PictureRecorder();
        paintSlideScene(
          Canvas(recorder),
          scene,
          1,
          (_) => null,
          step: step,
          elapsedMs: ms,
        );
        final picture = recorder.endRecording();
        final image = picture.toImageSync(200, 100);
        final data = await tester.runAsync(() => image.toByteData());
        final result = [
          for (final x in [20, 70, 120]) data!.getUint8((20 * 200 + x) * 4),
        ];
        image.dispose();
        picture.dispose();
        return result;
      }

      expect(await sample(0, 0), [233, 255, 255]);
      expect(await sample(1, 200), [255, 233, 255]);
      expect(await sample(1, 400), [255, 255, 233]);
      expect(await sample(2, 400), [255, 255, 255]);
      expect(await sample(0, 0), [233, 255, 255]);
    },
  );

  testWidgets(
    'embedded chart and chart sheet follow edits after saving and reopening',
    (tester) async {
      final charts = await tester.runAsync(() async {
        final file = File('${root.path}/budget.xlsx')
          ..writeAsBytesSync(storeZip(chartWorkbook()));
        final book = await SheetCore.open(file.path);
        try {
          expect(book.layout(0).charts.single['series'][0]['values'], [12, -9]);
          book.setCell(0, 0, 0, '=SUM(SEQUENCE(4,1,1,3))');
          expect(book.layout(1).charts.single['series'][0]['values'], [22, -9]);
          book.apply({
            'op': 'formatChart',
            'sheet': 1,
            'index': 0,
            'title': 'Plan & actual',
            'colors': [
              [0, 0x865ad0],
            ],
          });
          expect(book.layout(0).charts.single['title'], 'Plan & actual');
          expect(book.undo(), isNotNull);
          expect(book.layout(1).charts.single['title'], 'Expenses');
          expect(book.redo(), isNotNull);
          await book.save(file.path, SheetFormat.xlsx);
        } finally {
          book.close();
        }
        final again = await SheetCore.open(file.path);
        try {
          return again.layout(1).charts;
        } finally {
          again.close();
        }
      });
      expect(charts, hasLength(1));
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ChartGallery(charts!))),
      );
      expect(find.text('Plan & actual'), findsOneWidget);
      expect(charts.single['series'][0]['color'], 0x865ad0);
      await tester.tap(find.byTooltip('Show chart values'));
      await tester.pump();
      expect(find.text('May'), findsOneWidget);
      expect(find.text('22.0'), findsOneWidget);
      expect(find.text('-9.0'), findsOneWidget);
    },
    skip: !SheetCore.isAvailable,
  );

  test('edit a mixed slide chart, undo, save and replay a curved path', () async {
    final parts = chartDeck();
    parts['ppt/chart.xml'] = parts['ppt/chart.xml']!.replaceFirst(
      '</barChart>',
      '<axId val="11"/><axId val="12"/></barChart><lineChart><ser><tx><v>Rate</v></tx>'
          '<val><numLit><pt idx="0"><v>0.25</v></pt><pt idx="1"><v>0.75</v></pt></numLit></val>'
          '</ser><axId val="11"/><axId val="13"/></lineChart>'
          '<valAx><axId val="12"/><axPos val="l"/></valAx><valAx><axId val="13"/><axPos val="r"/></valAx>',
    );
    parts['ppt/one.xml'] = parts['ppt/one.xml']!.replaceFirst(
      '</par>',
      '<cTn presetClass="path" nodeType="clickEffect"><childTnLst>'
          '<animMotion origin="layout" path="M 0 0 C 0 0.5 0.5 0.5 0.5 0 E">'
          '<cBhvr><cTn dur="1200"/><tgtEl><spTgt spid="7"/></tgtEl></cBhvr></animMotion>'
          '</childTnLst></cTn></par>',
    );
    final path = '${root.path}/combo.pptx';
    File(path).writeAsBytesSync(storeZip(parts));
    final deck = await SlideCore.open(path);
    try {
      final chart = deck.scene(0).items.single.chart!;
      expect(chart['kind'], 'combo');
      expect(chart['series'][1]['secondary'], true);
      deck.apply({
        'op': 'formatChart',
        'slide': 0,
        'shape': 7,
        'title': 'Revenue <2027>',
        'colors': [
          [1, 0x2868c7],
        ],
      });
      expect(deck.scene(0).items.single.chart!['title'], 'Revenue <2027>');
      expect(deck.undo(), isTrue);
      expect(deck.scene(0).items.single.chart!['title'], 'Expenses');
      expect(deck.redo(), isTrue);
      await deck.save(path);
    } finally {
      deck.close();
    }
    final again = await SlideCore.open(path);
    try {
      final scene = again.scene(0);
      final chart = scene.items.single.chart!;
      expect(chart['title'], 'Revenue <2027>');
      expect(chart['series'][1]['color'], 0x2868c7);
      expect(chart['series'][1]['values'], [.25, .75]);
      final effect = scene.effects.last;
      expect(effect.kind, 'motion');
      expect(effect.duration, 1200);
      const size = Size(600, 400);
      expect(motionOffset(effect, size, 0), Offset.zero);
      expect(motionOffset(effect, size, .5).dy, closeTo(150, 1));
      expect(motionOffset(effect, size, 1), const Offset(300, 0));
      // The preview and vector PDF must both accept separate value axes.
      final recorder = ui.PictureRecorder();
      OfficeChart(chart).paint(Canvas(recorder), size);
      recorder.endRecording().dispose();
      expect(await again.exportPdf('${root.path}/combo.pdf'), 2);
    } finally {
      again.close();
    }
  }, skip: !SlideCore.isAvailable);

  testWidgets('narrow gallery can page, cancel and recolour a series', (
    tester,
  ) async {
    final charts = [
      for (final title in ['Cost', 'Units'])
        <String, dynamic>{
          'title': title,
          'kind': 'column',
          'grouping': '',
          'labels': ['May'],
          'editableTitle': true,
          'series': [
            <String, dynamic>{
              'name': 'Actual',
              'kind': 'column',
              'values': [5],
              'x': [],
            },
          ],
        },
    ];
    final edits = <Map<String, Object?>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 228,
            height: 400,
            child: ChartGallery(
              charts,
              dismissible: true,
              onEdit: (index, changes) {
                expect(index, 1);
                edits.add(changes);
                return charts;
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Next chart'));
    await tester.pump();
    expect(find.text('Units'), findsOneWidget);
    for (final action in ['Cancel', 'Apply']) {
      await tester.tap(find.byTooltip('Edit chart'));
      await tester.pumpAndSettle();
      final purple = find.byTooltip('Actual · Purple');
      await tester.ensureVisible(purple);
      await tester.pumpAndSettle();
      await tester.tap(purple);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      if (action == 'Cancel') expect(edits, isEmpty);
    }
    expect(edits.single, {
      'colors': [
        [0, 0x865ad0],
      ],
    });
  });

  testWidgets('all chart families paint sparse and negative series', (
    tester,
  ) async {
    for (final kind in [
      'bar',
      'column',
      'area',
      'line',
      'scatter',
      'pie',
      'doughnut',
    ]) {
      final chart = OfficeChart({
        'title': 'Sales',
        'kind': kind,
        'grouping': 'stacked',
        'labels': ['A', 'B', 'C', 'D'],
        'series': [
          for (final color in [0xff0000, 0x0000ff])
            {
              'color': color,
              'name': 'Sales',
              'values': [-2, null, 2, 5],
              'x': [-3, 0, 1, 2],
            },
        ],
      });
      final recorder = ui.PictureRecorder();
      chart.paint(Canvas(recorder), const Size(420, 300));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(420, 300);
      final pixels = await tester.runAsync(() => image.toByteData());
      expect(
        pixels!.buffer.asUint8List().where((v) => v < 150).length,
        greaterThan(1000),
        reason: kind,
      );
      image.dispose();
      picture.dispose();
    }
  });

  for (final reduce in [false, true]) {
    testWidgets(
      'enter, exit, reverse and advance a chart with reduced motion $reduce',
      (tester) async {
        final file = File('${root.path}/show.pptx')
          ..writeAsBytesSync(storeZip(chartDeck()));
        final deck = (await tester.runAsync(() => SlideCore.open(file.path)))!;
        final images = SlideImageCache(deck);
        addTearDown(() {
          images.dispose();
          deck.close();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduce),
              child: SlideShowScreen(deck: deck, images: images),
            ),
          ),
        );
        Future<void> waitForSlide() async {
          for (int i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        SlidePainter painter() => tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .whereType<SlidePainter>()
            .last;
        await waitForSlide();
        expect(painter().scene.items.single.chart!['title'], 'Expenses');
        expect(painter().step, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(painter().step, 1);
        expect(painter().elapsedMs, reduce ? 400 : 200);
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(680, 300));
        await tester.pumpAndSettle();
        expect(painter().step, 2);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(painter().step, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await waitForSlide();
        expect(find.text('2 / 2'), findsOneWidget);
        expect(painter().scene.transition?.kind, 'wipe');
        await tester.pumpWidget(const SizedBox());
      },
      skip: !SlideCore.isAvailable,
    );
  }
}
