import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path_provider/path_provider.dart';

import '../utils/error_logger.dart';
import 'ai_service.dart';

/// One conversation with the AI, kept so that it can be read again and
/// carried on.
class AiChat {
  AiChat({
    required this.id,
    this.documentPath,
    required this.createdAt,
    required this.updatedAt,
    List<AiMessage>? messages,
  }) : messages = messages ?? [];

  /// A new, empty chat, about [documentPath] when there is one.
  factory AiChat.start({String? documentPath}) {
    final now = DateTime.now();
    return AiChat(
      id: '${now.microsecondsSinceEpoch}-${_random.nextInt(1 << 30)}',
      documentPath: documentPath,
      createdAt: now,
      updatedAt: now,
    );
  }

  static final _random = math.Random();

  /// Also the name of the chat's file, so only letters, digits and dashes.
  final String id;

  /// The document the chat is about, or null for the assistant's own chat.
  final String? documentPath;
  final DateTime createdAt;
  DateTime updatedAt;
  final List<AiMessage> messages;

  /// What the chat list calls it: the first thing asked, on one line.
  String get title {
    for (final message in messages) {
      if (message.role != AiRole.user) continue;
      final text = message.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (text.isEmpty) continue;
      return text.length <= 80 ? text : '${text.substring(0, 79)}…';
    }
    return 'New chat';
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'id': id,
    if (documentPath != null) 'document': documentPath,
    'created': createdAt.toUtc().toIso8601String(),
    'updated': updatedAt.toUtc().toIso8601String(),
    'messages': [
      for (final message in messages)
        if (message.role != AiRole.system)
          {
            'role': message.role.name,
            'text': message.text,
            if (message.persistQuotes && message.quotes.isNotEmpty)
              'quotes': message.quotes,
            if (message.citations.isNotEmpty) 'citations': message.citations,
            if (message.tools.isNotEmpty)
              'tools': [
                for (final tool in message.tools)
                  {
                    'name': tool.name,
                    if (tool.ok != null) 'ok': tool.ok,
                    if (tool.summary.isNotEmpty) 'summary': tool.summary,
                    if (tool.savedPath != null) 'saved': tool.savedPath,
                  },
              ],
          },
    ],
  };

  /// The chat [json] describes, or null when it is not one.
  static AiChat? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final created = DateTime.tryParse('${json['created']}')?.toLocal();
    final updated = DateTime.tryParse('${json['updated']}')?.toLocal();
    if (id is! String || !_safeId.hasMatch(id) || created == null) return null;
    final messages = <AiMessage>[];
    for (final m
        in (json['messages'] is List ? json['messages'] as List : const [])) {
      if (m is! Map || m['text'] is! String) continue;
      final role = switch (m['role']) {
        'user' => AiRole.user,
        'assistant' => AiRole.assistant,
        _ => null,
      };
      if (role == null) continue;
      messages.add(
        AiMessage(
          role: role,
          text: m['text'] as String,
          quotes: {
            if (m['quotes'] case final Map quotes)
              for (final entry in quotes.entries)
                if (entry.key is String && entry.value is String)
                  entry.key as String: entry.value as String,
          },
          citations: [
            for (final c
                in (m['citations'] is List ? m['citations'] as List : const []))
              if (c is String) c,
          ],
          tools: [
            for (final t
                in (m['tools'] is List ? m['tools'] as List : const []))
              if (t is Map && t['name'] is String)
                AiToolRecord(
                  name: t['name'] as String,
                  args: const {},
                  ok: t['ok'] is bool ? t['ok'] as bool : null,
                  summary: t['summary'] is String ? t['summary'] as String : '',
                  savedPath: t['saved'] is String ? t['saved'] as String : null,
                ),
          ],
        ),
      );
    }
    return AiChat(
      id: id,
      documentPath: json['document'] is String
          ? json['document'] as String
          : null,
      createdAt: created,
      updatedAt: updated ?? created,
      messages: messages,
    );
  }

  static final _safeId = RegExp(r'^[A-Za-z0-9-]{1,64}$');
}

/// The AI chats kept on this phone: one JSON file each, in the app's
/// private support folder (`ai_chats`). They never leave the phone. The
/// newest [maxChats] are kept, and older ones are deleted as new ones come.
class AiChatStore {
  AiChatStore({Future<Directory> Function()? directory, this.maxChats = 200})
    : _directory = directory ?? _defaultDirectory;

  static final AiChatStore instance = AiChatStore();

  final Future<Directory> Function() _directory;
  final int maxChats;

  static Future<Directory> _defaultDirectory() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/ai_chats');

  Future<Directory> _folder() async =>
      (await _directory()).create(recursive: true);

  File _file(Directory folder, String id) => File('${folder.path}/$id.json');

  /// Every chat kept, the most recently used first. A file that cannot be
  /// read is left out.
  Future<List<AiChat>> list() async {
    final folder = await _folder();
    final chats = <AiChat>[];
    await for (final entry in folder.list(followLinks: false)) {
      if (entry is! File || !entry.path.endsWith('.json')) continue;
      final chat = await _read(entry);
      if (chat != null) chats.add(chat);
    }
    chats.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return chats;
  }

  /// The chat [id], or null when it is not kept (any more).
  Future<AiChat?> load(String id) async {
    if (!AiChat._safeId.hasMatch(id)) return null;
    final file = _file(await _folder(), id);
    return file.existsSync() ? _read(file) : null;
  }

  /// Whether the chat [id] is kept.
  Future<bool> contains(String id) async {
    if (!AiChat._safeId.hasMatch(id)) return false;
    return _file(await _folder(), id).existsSync();
  }

  /// Keep [chat]. A chat with nothing said in it is not kept.
  ///
  /// Once the folder is known, the chat is written in one go, without
  /// waiting in between: a chat's file is a few kilobytes, and so two saves
  /// can never interleave. Each writes the chat as it is at that moment, so
  /// the save that runs last always keeps the newest state.
  Future<void> save(AiChat chat) async {
    if (chat.messages.isEmpty) return;
    try {
      final folder = await _folder();
      final file = _file(folder, chat.id);
      final partial = File('${file.path}.partial');
      partial.writeAsBytesSync(utf8.encode(jsonEncode(chat.toJson())));
      partial.renameSync(file.path);
      _trim(folder);
    } catch (e, stack) {
      logError('AiChatStore.save', e, stack);
    }
  }

  Future<void> delete(String id) async {
    if (!AiChat._safeId.hasMatch(id)) return;
    try {
      final file = _file(await _folder(), id);
      if (file.existsSync()) file.deleteSync();
    } catch (e, stack) {
      logError('AiChatStore.delete', e, stack);
    }
  }

  Future<void> deleteAll() async {
    try {
      final folder = await _directory();
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    } catch (e, stack) {
      logError('AiChatStore.deleteAll', e, stack);
    }
  }

  Future<AiChat?> _read(File file) async {
    try {
      return AiChat.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  /// Deletes the least recently saved chats past [maxChats].
  void _trim(Directory folder) {
    final files = [
      for (final entry in folder.listSync(followLinks: false))
        if (entry is File && entry.path.endsWith('.json'))
          (entry, entry.statSync().modified),
    ];
    if (files.length <= maxChats) return;
    files.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (file, _) in files.skip(maxChats)) {
      file.deleteSync();
    }
  }
}
