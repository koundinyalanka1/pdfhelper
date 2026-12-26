import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/providers/theme_provider.dart';
import 'package:pdfhelper/screens/ai_screen.dart';
import 'package:pdfhelper/services/document_router.dart';
import 'package:pdfhelper/services/draft_service.dart';
import 'package:pdfhelper/services/editor_draft.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_path_provider.dart';

/// The "Ask AI" button on a document screen, through the text editor and
/// the real text engine:
///   eval "$(bash scripts/build_libs.sh env)"
///   flutter test test/screens/ask_ai_document_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_ask_ai');
    FakePathProvider.install(root);
    SharedPreferences.setMockInitialValues({});
    EditorDraft.serviceOverride = DraftService(
      directory: Directory('${root.path}/Drafts'),
    );
    // The AI starts on its built-in model: tests have no native runtime.
    LiteRtGemmaRuntime.availableOverride = false;
  });

  tearDown(() {
    LiteRtGemmaRuntime.availableOverride = null;
    EditorDraft.serviceOverride = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  Widget app(String path) => ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    // As every way into a file opens it.
    child: MaterialApp(home: DocumentRouter.screenFor(path)),
  );

  /// Let isolate work (opening, saving, indexing) finish, then rebuild.
  Future<void> flush(WidgetTester tester, {int rounds = 12}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  String editorText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField).last).controller!.text;

  final askAi = find.byTooltip('Ask AI');
  final available = TextCore.isAvailable;

  testWidgets('asks the AI about the file on screen', (tester) async {
    final file = File('${root.path}/notes.txt')..writeAsStringSync('Rice 50\n');
    await tester.pumpWidget(app(file.path));
    await flush(tester);
    expect(askAi, findsOneWidget);

    await tester.tap(askAi);
    await flush(tester, rounds: 20);
    expect(
      tester.widget<AiScreen>(find.byType(AiScreen)).documentPath,
      file.path,
    );
    expect(find.text('Ask this Text'), findsOneWidget);
  }, skip: !available);

  testWidgets('saves unsaved changes first, when the user agrees', (
    tester,
  ) async {
    final file = File('${root.path}/notes.txt')..writeAsStringSync('Rice 50\n');
    await tester.pumpWidget(app(file.path));
    await flush(tester);
    await tester.enterText(find.byType(TextField).last, 'Rice 60\n');
    await tester.pump();

    await tester.tap(askAi);
    await flush(tester, rounds: 3);
    expect(find.text('Save the document first?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await flush(tester, rounds: 3);
    expect(find.byType(AiScreen), findsNothing);
    expect(file.readAsStringSync(), 'Rice 50\n');

    await tester.tap(askAi);
    await flush(tester, rounds: 3);
    await tester.tap(find.text('Save and ask'));
    await flush(tester, rounds: 20);
    expect(file.readAsStringSync(), 'Rice 60\n');
    expect(find.byType(AiScreen), findsOneWidget);
  }, skip: !available);

  testWidgets('shows the changes the AI made to the file', (tester) async {
    final file = File('${root.path}/notes.txt')..writeAsStringSync('Rice 50\n');
    await tester.pumpWidget(app(file.path));
    await flush(tester);
    await tester.tap(askAi);
    await flush(tester, rounds: 20);
    expect(find.byType(AiScreen), findsOneWidget);

    // What the AI's text tool does: save its edit into the file.
    file.writeAsStringSync('Rice 50\nDal 80\n');
    await tester.pageBack();
    // Long enough for the AI's page to finish closing.
    await flush(tester, rounds: 40);

    expect(find.byType(AiScreen), findsNothing);
    expect(editorText(tester), 'Rice 50\nDal 80\n');
    expect(find.text("Showing the AI's changes"), findsOneWidget);
  }, skip: !available);

  testWidgets('a file the AI left alone is not opened again', (tester) async {
    final file = File('${root.path}/notes.txt')..writeAsStringSync('Rice 50\n');
    await tester.pumpWidget(app(file.path));
    await flush(tester);
    await tester.enterText(find.byType(TextField).last, 'Rice 50\nTea 20\n');
    await tester.pump();
    await tester.tap(askAi);
    await flush(tester, rounds: 3);
    await tester.tap(find.text('Save and ask'));
    await flush(tester, rounds: 20);

    await tester.pageBack();
    // Long enough for the AI's page to finish closing.
    await flush(tester, rounds: 40);
    expect(editorText(tester), 'Rice 50\nTea 20\n');
    expect(find.text("Showing the AI's changes"), findsNothing);
  }, skip: !available);
}
