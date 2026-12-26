import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:pdfhelper/widgets/chat_markdown.dart';

/// AI answers drawn as formatted text. The drawing tests need the text
/// engine:
///   eval "$(bash scripts/build_libs.sh env)"
///   flutter test test/widgets/chat_markdown_test.dart
void main() {
  final available = TextCore.isAvailable && TextCore.canReadMarkup;

  group('keepLineBreaks', () {
    test('marks the line breaks inside a paragraph as hard ones', () {
      expect(
        ChatMarkdown.keepLineBreaks('Dear Sir,\nI need two days off.\nRavi'),
        'Dear Sir,  \nI need two days off.  \nRavi',
      );
    });

    test('leaves paragraph gaps and the block that follows a line alone', () {
      const text =
          'Things to buy:\n- Rice\n- Dal\n\n## Totals\nRice 50\n\n1. One\n2. Two';
      expect(
        ChatMarkdown.keepLineBreaks(text),
        'Things to buy:\n- Rice\n- Dal\n\n## Totals\nRice 50\n\n1. One\n2. Two',
      );
    });

    test('keeps code fences and table rows as written', () {
      const text =
          '```\nx = 1\ny = 2\n```\n| Item | Cost |\n|---|---|\n| Rice | 50 |';
      expect(ChatMarkdown.keepLineBreaks(text), text);
    });

    test('a fence closes only with the same mark', () {
      expect(
        ChatMarkdown.keepLineBreaks('~~~\na\n```\nb\n~~~\nc\nd'),
        '~~~\na\n```\nb\n~~~\nc  \nd',
      );
    });
  });

  group('drawing', () {
    Widget bubble(String text) => MaterialApp(
      home: Scaffold(body: ChatMarkdown(text, color: Colors.black87)),
    );

    /// Every styled run drawn, in order.
    List<TextSpan> spans(WidgetTester tester) {
      final out = <TextSpan>[];
      for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
        rich.text.visitChildren((span) {
          if (span is TextSpan && span.text != null) out.add(span);
          return true;
        });
      }
      return out;
    }

    Finder shows(String text) => find.textContaining(text, findRichText: true);

    testWidgets('headings and bold text lose their Markdown marks', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubble('## Leave letter\n\nPlease grant **two days** of leave.'),
      );
      expect(shows('#'), findsNothing);
      expect(shows('**'), findsNothing);

      final runs = spans(tester);
      final heading = runs.firstWhere((s) => s.text == 'Leave letter');
      expect(heading.style!.fontWeight, FontWeight.w700);
      expect(heading.style!.fontSize, greaterThan(14));
      final bold = runs.firstWhere((s) => s.text == 'two days');
      expect(bold.style!.fontWeight, FontWeight.w700);
    }, skip: !available);

    testWidgets('a letter keeps its lines', (tester) async {
      await tester.pumpWidget(bubble('Dear Sir,\nI need leave.\nRavi'));
      expect(shows('Dear Sir,\nI need leave.\nRavi'), findsOneWidget);
    }, skip: !available);

    testWidgets('lists show bullets and numbers, not stars', (tester) async {
      await tester.pumpWidget(bubble('* Rice\n* Dal\n\n1. Wash\n2. Cook'));
      expect(shows('*'), findsNothing);
      expect(find.text('•'), findsNWidgets(2));
      expect(find.text('1.'), findsOneWidget);
      expect(find.text('2.'), findsOneWidget);
      expect(find.text('Rice'), findsOneWidget);
      expect(find.text('Cook'), findsOneWidget);
    }, skip: !available);

    testWidgets('tables and code are drawn as such', (tester) async {
      await tester.pumpWidget(
        bubble(
          '| Item | Cost |\n|---|---:|\n| Rice | 50 |\n\n```\ntotal = 50\n```',
        ),
      );
      expect(find.byType(Table), findsOneWidget);
      expect(find.text('Item'), findsOneWidget);
      expect(find.text('50'), findsOneWidget);
      expect(shows('|'), findsNothing);
      final code = tester.widget<Text>(find.text('total = 50'));
      expect(code.style!.fontFamily, 'monospace');
    }, skip: !available);
  });

  group('plainText', () {
    test('drops the marks and keeps the structure', () {
      expect(
        ChatMarkdown.plainText(
          '## Shopping\n\nBuy **rice** and *dal*.\n\n'
          '- Rice\n- Dal\n\n1. Wash\n2. Cook',
        ),
        'Shopping\n\nBuy rice and dal.\n\n• Rice\n• Dal\n\n1. Wash\n2. Cook',
      );
    }, skip: !available);

    test('keeps a letter\'s lines and a table\'s cells', () {
      expect(
        ChatMarkdown.plainText(
          'Dear Sir,\nThank you.\n\n| Item | Cost |\n|---|---|\n| Rice | 50 |',
        ),
        'Dear Sir,\nThank you.\n\nItem | Cost\nRice | 50',
      );
    }, skip: !available);
  });
}
