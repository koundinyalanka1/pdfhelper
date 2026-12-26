import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfhelper/ai/ai_chat_store.dart';
import 'package:pdfhelper/ai/ai_service.dart';

/// Chats kept on the phone, and the recap that lets a reopened one carry on.
void main() {
  late Directory root;
  late AiChatStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dochelper_ai_chats');
    store = AiChatStore(directory: () async => Directory('${root.path}/chats'));
  });

  tearDown(() => root.deleteSync(recursive: true));

  AiChat chat(String question, {String? document, DateTime? at}) {
    final c = AiChat.start(documentPath: document);
    c.messages
      ..add(AiMessage(role: AiRole.user, text: question))
      ..add(
        AiMessage(
          role: AiRole.assistant,
          text: '**Done.**',
          citations: ['p. 2'],
          tools: [
            AiToolRecord(
              name: 'word_edit',
              args: const {'action': 'create'},
              ok: true,
              summary: 'saved Leave.docx',
              savedPath: '/docs/Leave.docx',
            ),
          ],
        ),
      );
    if (at != null) c.updatedAt = at;
    return c;
  }

  test('a chat comes back as it was kept', () async {
    final kept = chat('Draft a leave letter', document: '/docs/Notes.txt');
    await store.save(kept);

    final back = (await store.load(kept.id))!;
    expect(back.id, kept.id);
    expect(back.documentPath, '/docs/Notes.txt');
    expect(back.title, 'Draft a leave letter');
    expect(back.messages.map((m) => (m.role, m.text)), [
      (AiRole.user, 'Draft a leave letter'),
      (AiRole.assistant, '**Done.**'),
    ]);
    final answer = back.messages.last;
    expect(answer.citations, ['p. 2']);
    expect(answer.tools.single.name, 'word_edit');
    expect(answer.tools.single.ok, isTrue);
    expect(answer.tools.single.summary, 'saved Leave.docx');
    expect(answer.tools.single.savedPath, '/docs/Leave.docx');
    expect(answer.isStreaming, isFalse);
  });

  test('chats are listed most recent first', () async {
    await store.save(chat('first', at: DateTime(2026, 11, 1)));
    await store.save(chat('third', at: DateTime(2026, 11, 3)));
    await store.save(chat('second', at: DateTime(2026, 11, 2)));
    expect((await store.list()).map((c) => c.title), [
      'third',
      'second',
      'first',
    ]);
  });

  test('a chat with nothing said in it is not kept', () async {
    final empty = AiChat.start();
    await store.save(empty);
    expect(await store.contains(empty.id), isFalse);
    expect(await store.list(), isEmpty);
  });

  test('chats can be deleted one at a time or all at once', () async {
    final a = chat('a');
    final b = chat('b');
    await store.save(a);
    await store.save(b);

    await store.delete(a.id);
    expect(await store.contains(a.id), isFalse);
    expect((await store.list()).single.id, b.id);

    await store.deleteAll();
    expect(await store.list(), isEmpty);
  });

  test('a file that cannot be read is left out', () async {
    await store.save(chat('kept'));
    File('${root.path}/chats/broken.json').writeAsStringSync('{not json');
    File('${root.path}/chats/other.json').writeAsStringSync('{"id": "../x"}');
    expect((await store.list()).single.title, 'kept');
  });

  test('only the newest chats are kept', () async {
    final small = AiChatStore(
      directory: () async => Directory('${root.path}/few'),
      maxChats: 2,
    );
    final chats = [chat('one'), chat('two'), chat('three')];
    for (final c in chats) {
      await small.save(c);
      // Saved at distinct times, so the oldest is clear.
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect((await small.list()).map((c) => c.title).toSet(), {'two', 'three'});
  });

  test('a chat is called by the first thing asked, on one line', () {
    final c = AiChat.start();
    expect(c.title, 'New chat');
    c.messages.add(AiMessage(role: AiRole.user, text: '  Make a\n  budget  '));
    expect(c.title, 'Make a budget');
    c.messages
      ..clear()
      ..add(AiMessage(role: AiRole.user, text: 'x' * 100));
    expect(c.title, '${'x' * 79}…');
  });

  test('an id that is not a plain name is refused', () {
    expect(
      AiChat.fromJson({
        'id': '../../evil',
        'created': DateTime(2026).toIso8601String(),
      }),
      isNull,
    );
  });

  group('withRecap', () {
    test('a message with nothing before it goes as it is', () {
      expect(AiService.withRecap('Hello', const []), 'Hello');
    });

    test('earlier turns come first, labelled, in order', () {
      final recap = AiService.withRecap('Make it shorter', [
        AiMessage(role: AiRole.user, text: 'Draft a leave letter'),
        AiMessage(role: AiRole.assistant, text: 'Dear Sir, ...'),
      ]);
      expect(
        recap,
        'Earlier in this conversation:\n\n'
        'User: Draft a leave letter\n\n'
        'Assistant: Dear Sir, ...\n\n'
        'Carry on from there. The user now says:\nMake it shorter',
      );
    });

    test('a long chat keeps its latest turns, within the budget', () {
      final earlier = [
        for (var i = 0; i < 40; i++)
          AiMessage(
            role: i.isEven ? AiRole.user : AiRole.assistant,
            text: 'turn $i ${'word ' * 40}',
          ),
      ];
      final recap = AiService.withRecap('next', earlier);
      expect(recap, contains('turn 39 '));
      expect(recap, isNot(contains('turn 0 ')));
      expect(recap.length, lessThan(AiService.recapCharacters + 300));
    });
  });
}
