import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:pdfhelper/ai/ai_chat_store.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/ai_screen.dart';
import 'package:pdfhelper/widgets/chat_markdown.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_path_provider.dart';

/// The AI's chat screen on its built-in model, whose answers are fixed: its
/// reply to a question without a document is Markdown ("Download
/// **Gemma 4 E2B** ...").
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_ai_screen');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    LiteRtGemmaRuntime.availableOverride = false;
  });

  tearDown(() {
    LiteRtGemmaRuntime.availableOverride = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  Widget app() => ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    child: const MaterialApp(home: AiScreen()),
  );

  /// Real time for file work and the model, then frames.
  Future<void> flush(WidgetTester tester, {int rounds = 10}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  /// The chats kept on disk, read there directly: a future of the store's,
  /// made under the test's fake clock, would never finish inside
  /// `runAsync`.
  List<AiChat> keptChats() {
    final folder = Directory('${root.path}/support/ai_chats');
    if (!folder.existsSync()) return const [];
    return [
      for (final file in folder.listSync().whereType<File>())
        if (file.path.endsWith('.json'))
          AiChat.fromJson(jsonDecode(file.readAsStringSync()))!,
    ];
  }

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(find.byType(TextField), question);
    await tester.tap(find.byTooltip('Send'));
    await flush(tester);
  }

  testWidgets('an answer is drawn formatted, not as Markdown', (tester) async {
    await tester.pumpWidget(app());
    await flush(tester);
    await ask(tester, 'hello');

    final answer = find.byType(ChatMarkdown);
    expect(answer, findsOneWidget);
    expect(
      find.descendant(
        of: answer,
        matching: find.textContaining('**', findRichText: true),
      ),
      findsNothing,
    );
    final runs = <TextSpan>[];
    for (final rich in tester.widgetList<RichText>(
      find.descendant(of: answer, matching: find.byType(RichText)),
    )) {
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text != null) runs.add(span);
        return true;
      });
    }
    expect(
      runs.firstWhere((s) => s.text == 'Gemma 4 E2B').style!.fontWeight,
      FontWeight.w700,
    );
  }, skip: !TextCore.isAvailable);

  testWidgets('a document suggestion and a typed question use the open file', (
    tester,
  ) async {
    final doc = File('${root.path}/notice.txt')
      ..writeAsStringSync('The registration fee is 317 rupees per candidate.');
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ThemeProvider(),
        child: MaterialApp(home: AiScreen(documentPath: doc.path)),
      ),
    );
    await flush(tester);
    final suggestion = find.widgetWithText(
      OutlinedButton,
      'List the key points.',
    );
    await tester.scrollUntilVisible(
      suggestion,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(suggestion);
    await flush(tester, rounds: 20);
    expect(keptChats().single.messages.last.text, contains('317 rupees'));

    await ask(tester, 'What is the registration fee?');
    final chat = keptChats().single;
    expect(chat.messages, hasLength(4));
    expect(chat.messages.last.text, contains('317 rupees'));
    expect(chat.messages.last.citations, contains('p. 1'));
  });

  testWidgets('a chat is kept, and can be opened again from the list', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester);
    await ask(tester, 'Draft a leave letter');

    final kept = keptChats();
    expect(kept.single.title, 'Draft a leave letter');
    expect(kept.single.messages, hasLength(2));

    await tester.tap(find.byTooltip('New chat'));
    await flush(tester);
    expect(find.text('Draft a leave letter'), findsNothing);
    expect(find.text('Try asking'), findsOneWidget);

    await tester.tap(find.byTooltip('Previous chats'));
    await flush(tester);
    expect(find.text('Previous chats'), findsOneWidget);
    await tester.tap(find.text('Draft a leave letter'));
    // Long enough for the list's page to finish closing.
    await flush(tester, rounds: 25);

    expect(find.text('Previous chats'), findsNothing);
    expect(find.text('Draft a leave letter'), findsOneWidget);
    expect(find.byType(ChatMarkdown), findsOneWidget);
  });

  testWidgets('deleting the chat on screen starts a new one', (tester) async {
    await tester.pumpWidget(app());
    await flush(tester);
    await ask(tester, 'Make a budget');

    await tester.tap(find.byTooltip('Previous chats'));
    await flush(tester);
    expect(find.textContaining('Open now'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete chat'));
    await flush(tester, rounds: 3);
    expect(find.text('Delete this chat?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await flush(tester);
    expect(find.text('No chats yet'), findsOneWidget);

    await tester.pageBack();
    await flush(tester);
    expect(find.text('Make a budget'), findsNothing);
    expect(find.text('Try asking'), findsOneWidget);
    expect(keptChats(), isEmpty);
  });
}
