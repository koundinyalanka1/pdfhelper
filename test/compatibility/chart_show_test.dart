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
      expect(find.text('Expenses'), findsOneWidget);
      await tester.tap(find.byTooltip('Show chart values'));
      await tester.pump();
      expect(find.text('May'), findsOneWidget);
      expect(find.text('22.0'), findsOneWidget);
      expect(find.text('-9.0'), findsOneWidget);
    },
    skip: !SheetCore.isAvailable,
  );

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
