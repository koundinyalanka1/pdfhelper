// Run on pdfhelper_api36_16kb with the DocHelper Gemma model selected.
// A clean test emulator can supply its local bundle with
// --dart-define=DOCHELPER_TEST_MODEL_PATH=/data/local/tmp/dochelper-gemma4-e2b-v1.litertlm
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfhelper/ai/ai_model.dart';
import 'package:pdfhelper/ai/ai_service.dart';
import 'package:pdfhelper/ai/litert_ai_model.dart';
import 'package:pdfhelper/services/pdf_core_service.dart';

import '../test/support/text_pdf_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Gemma answers a fee question and its deadline follow-up from the PDF',
    (tester) async {
      await tester.runAsync(() async {
        final dir = await (await getTemporaryDirectory()).createTemp(
          'ai_notice_',
        );
        final source = writeTextPdfFixture(dir, [
          'The registration fee is 317 rupees.',
          'Payment deadline: 19 August 2027.',
        ]);
        const bundle = String.fromEnvironment('DOCHELPER_TEST_MODEL_PATH');
        final service = AiService.instance;
        try {
          await PdfCoreService.probe();
          await LiteRtGemmaRuntime.initialize();
          AiService chat = service;
          if (bundle.isNotEmpty) {
            final model = LiteRtGemmaModel(
              AiModelDescriptor(
                id: 'smoke.local',
                name: 'DocHelper Gemma',
                filePath: bundle,
                runtime: AiRuntime.liteRtLm,
              ),
            );
            await model.load();
            chat = AiService.withModel(model);
          }
          try {
            await chat.openDocument(source.path);
            expect(
              chat.supportsToolCalling,
              isTrue,
              reason: 'Select the installed Gemma model',
            );
            for (final turn in [
              ('What is the registration fee?', RegExp(r'\b317\b'), 'p. 1'),
              (
                'By when must I pay it?',
                RegExp(
                  r'19.{0,12}August|August.{0,12}19|2027-08-19',
                  caseSensitive: false,
                ),
                'p. 2',
              ),
            ]) {
              List<String> sources = [];
              final answer = await chat
                  .sendMessage(
                    turn.$1,
                    previousQuestion: turn.$3 == 'p. 2'
                        ? 'registration fee'
                        : null,
                    onCitations: (c) => sources = c,
                  )
                  .last
                  .timeout(const Duration(minutes: 5));
              expect(answer, matches(turn.$2));
              // The answer must cite the page or the UI must offer that source.
              expect(
                answer.contains('[${turn.$3}]') || sources.contains(turn.$3),
                isTrue,
              );
            }
          } finally {
            await chat.resetConversation();
            chat.closeDocument();
            await chat.unloadActiveModel();
          }
        } finally {
          await dir.delete(recursive: true);
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
