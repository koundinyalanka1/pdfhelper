import 'dart:io';

import 'package:flutter_edge_ai/flutter_edge_ai.dart' show Tool;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:pdfhelper/ai/ai_model.dart';
import 'package:pdfhelper/ai/ai_service.dart';
import 'package:pdfhelper/ai/extractive_model.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/services/pdf_core_service.dart';

import '../support/fake_path_provider.dart';
import '../support/text_pdf_fixture.dart';

class _RecordingModel extends ToolCapableAiModel {
  @override
  AiModelDescriptor get descriptor => LiteRtGemmaRuntime.gemma4E2bDescriptor;
  @override
  bool get isLoaded => true;
  String message = '';
  bool edit = false;

  @override
  Stream<AiAgentEvent> chatWithTools({
    required String userMessage,
    required String systemInstruction,
    required List<Tool> tools,
    required Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
    onToolCall,
    int maxToolTurns = 8,
    Future<void>? cancelled,
  }) async* {
    message = userMessage;
    if (edit) {
      expect(tools.map((t) => t.name), contains('text_edit'));
      final result = await onToolCall('text_edit', {
        'action': 'set_text',
        'text': 'The revised deadline is September 17.',
      });
      expect(result['ok'], isTrue);
      edit = false;
    }
    yield const AiTextDelta('answer');
  }

  @override
  Future<void> load() async {}
  @override
  Future<void> resetChat() async {}
  @override
  Future<void> dispose() async {}
  @override
  Stream<String> generate(
    String prompt, {
    int maxTokens = 512,
    double temperature = 0.2,
    Future<void>? cancelled,
  }) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_document_chat');
    FakePathProvider.install(root);
    LiteRtGemmaRuntime.availableOverride = false;
  });
  tearDown(() {
    LiteRtGemmaRuntime.availableOverride = null;
    FakePathProvider.restore();
    root.deleteSync(recursive: true);
  });

  test(
    'ordinary PDF questions, suggestions and follow-ups send cited text to tool chat',
    () async {
      await PdfCoreService.probe();
      final doc = writeTextPdfFixture(root, [
        'Applications open on the first Monday of August.',
        'The registration fee is exactly 317 rupees per candidate.',
        'Keep the signed receipt for the district office.',
      ]);
      final model = _RecordingModel();
      final service = AiService.withModel(model);
      await service.openDocument(doc.path);
      for (final question in service.suggestedQuestions()) {
        await service.sendMessage(question).last;
        expect(model.message, contains('317 rupees'));
        expect(model.message, endsWith(question));
      }
      for (final question in [
        'What is the registration fee?',
        'And for whom?',
      ]) {
        List<String>? sources;
        await service
            .sendMessage(
              question,
              previousQuestion: 'registration fee',
              onCitations: (c) => sources = c,
            )
            .last;
        expect(model.message, contains('317 rupees'));
        expect(sources, isNotEmpty);
        for (final source in sources!) {
          expect(model.message, contains('[$source]'));
        }
      }
      service.closeDocument();
      await service.sendMessage('Hello').last;
      expect(model.message, 'Hello');
    },
    skip: Platform.environment['PDF_CORE_LIB_PATH'] == null,
  );

  test('retrieves a detail in Telugu beyond the overview excerpts', () async {
    final model = _RecordingModel();
    final service = AiService.withModel(model);
    final doc = File('${root.path}/budget.txt')
      ..writeAsStringSync(
        [
          'Opening background. ' * 250,
          'సరుకుల ధర 731 రూపాయలు.',
          'Closing background. ' * 310,
        ].join('\n'),
      );
    await service.openDocument(doc.path);
    await service.sendMessage('సరుకుల ధర ఎంత?').last;
    expect(model.message, contains('731 రూపాయలు'));
    expect(model.message.length, lessThan(2200));
  });

  test('a workbook cites actual sheet names and cell ranges', () async {
    final book = SheetCore.create();
    final path = '${root.path}/budget.xlsx';
    final name = book.info().sheets.first.name;
    try {
      book.setCell(0, 12, 1, 'Registration');
      book.setCell(0, 12, 3, '317');
      await book.save(path, SheetFormat.xlsx);
    } finally {
      book.close();
    }
    final model = _RecordingModel();
    final service = AiService.withModel(model);
    await service.openDocument(path);
    Map<String, String> quotes = {};
    await service
        .sendMessage(
          'What is the registration fee?',
          onQuotes: (q) => quotes = q,
        )
        .last;
    expect(quotes['$name!B13:D13'], contains('D13=317'));
    expect(service.suggestedQuestions().join(' '), contains('totals'));
  }, skip: !SheetCore.isAvailable);

  test('a selection supplies the cited passage from its page', () async {
    await PdfCoreService.probe();
    final doc = writeTextPdfFixture(root, [
      'An unrelated introduction.',
      'Notice: bring the signed form.',
    ]);
    final model = _RecordingModel();
    final service = AiService.withModel(model);
    await service.openDocument(doc.path);
    Map<String, String> quotes = {};
    await service
        .sendMessage(
          'Explain this selection.',
          visiblePage: 1,
          selection: 'bring the signed form',
          onQuotes: (q) => quotes = q,
        )
        .last;
    expect(quotes, {'p. 2': 'bring the signed form'});
    expect(
      model.message,
      contains('Selected text [p. 2] bring the signed form'),
    );
    expect(model.message, isNot(contains('unrelated')));
    expect(
      service.suggestedQuestions(),
      contains('What do I need to fill in?'),
    );
  }, skip: Platform.environment['PDF_CORE_LIB_PATH'] == null);

  test('next turn reads text saved by a document editing tool', () async {
    final doc = File('${root.path}/notice.txt')
      ..writeAsStringSync('The original deadline is April 12.');
    final model = _RecordingModel()..edit = true;
    final service = AiService.withModel(model);
    await service.openDocument(doc.path);
    await service
        .sendMessage(
          'Change the deadline to September 17.',
          confirmEdit: (_) async => true,
        )
        .last;
    await service.sendMessage('What is the deadline?').last;
    expect(model.message, contains('September 17'));
    expect(model.message, isNot(contains('April 12')));
  }, skip: !TextCore.isAvailable);

  test(
    'built-in reader answers key points even without a matching keyword',
    () async {
      final doc = File('${root.path}/notice.txt')
        ..writeAsStringSync(
          'Applicants must bring two signed copies of the receipt.',
        );
      final model = ExtractiveModel();
      await model.load();
      final service = AiService.withModel(model);
      await service.openDocument(doc.path);
      final answer = await service.sendMessage('List the key points.').last;
      expect(answer, contains('two signed copies'));
    },
  );
}
