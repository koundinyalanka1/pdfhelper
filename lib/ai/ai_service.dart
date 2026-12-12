import 'dart:async';
import 'dart:io';

import '../models/doc_kind.dart';
import '../services/pdf_core_service.dart';
import 'ai_model.dart';
import 'doc_tools.dart';
import 'document_index.dart';
import 'extractive_model.dart';
import 'litert_ai_model.dart';
import 'model_store.dart';

/// Record of one tool call executed during an assistant turn.
class AiToolRecord {
  AiToolRecord({
    required this.name,
    required this.args,
    this.ok,
    this.summary = '',
    this.savedPath,
  });

  final String name;
  final Map<String, dynamic> args;
  bool? ok;
  String summary;
  String? savedPath;
  bool retryPublication = false;
}

/// One turn in an AI conversation (general assistant or document-scoped).
class AiMessage {
  AiMessage({
    required this.role,
    required this.text,
    this.citations = const [],
    this.tools = const [],
    this.isStreaming = false,
  });

  final AiRole role;
  String text;

  /// Page ranges or sources the answer drew on, e.g. `['p. 3', 'pp. 7–8']`.
  List<String> citations;

  /// DocHelper Rust-engine / web tools invoked during this assistant turn.
  List<AiToolRecord> tools;

  bool isStreaming;
}

enum AiRole { user, assistant, system }

/// Orchestrates on-device Gemma 4 E2B (via LiteRT-LM) + Rust engine tools +
/// multi-format document retrieval + optional keyless web search.
class AiService {
  AiService._();
  static final AiService instance = AiService._();

  LocalAiModel? _model;
  AiDocumentIndex? _index;
  String? _indexedPath;
  String? _indexedCanonical;
  String _indexedPassword = '';
  (int, DateTime, DateTime)? _revision;
  int _generation = 0;

  Future<(int, DateTime, DateTime)> _fileRevision(String path) async {
    final stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) {
      throw AiException('The document is no longer available.');
    }
    return (stat.size, stat.modified, stat.changed);
  }

  Future<AiDocumentIndex?> _currentIndex() async {
    final path = _indexedPath;
    return path == null ? null : openDocument(path, password: _indexedPassword);
  }

  LocalAiModel get model => _model ?? ExtractiveModel();
  AiDocumentIndex? get index => _index;
  String? get activeDocumentPath => _indexedPath;

  /// True when answers come from the no-weights fallback rather than Gemma 4
  /// or another neural model.
  bool get isUsingFallbackModel =>
      model.descriptor.runtime == AiRuntime.builtIn;

  bool get supportsToolCalling => model is ToolCapableAiModel;

  /// Load (or reload) the user's selected model.
  Future<LocalAiModel> ensureModel({bool reload = false}) async {
    await LiteRtGemmaRuntime.initialize();
    if (_model != null && !reload && _model!.isLoaded) return _model!;
    if (reload) await _model?.dispose();
    final loaded = await AiModelStore.instance.loadActiveModel();
    await loaded.load();
    return _model = loaded;
  }

  /// Build the retrieval index for ANY supported document (PDF, Word, Excel,
  /// PowerPoint, Text, Archive). Cached per path.
  Future<AiDocumentIndex> openDocument(
    String path, {
    String password = '',
    bool force = false,
    void Function(String stage)? onProgress,
  }) async {
    final generation = ++_generation;
    final canonical = await File(path).resolveSymbolicLinks();
    final revision = await _fileRevision(path);
    if (generation != _generation) throw AiException('The active document changed.');
    if (!force && _indexedPath == path && _indexedPassword == password &&
        _indexedCanonical == canonical && _revision == revision && _index != null) {
      return _index!;
    }

    final kind = DocKind.ofPath(path);
    if (kind == DocKind.pdf && !PdfCoreService.isAvailable) {
      throw AiException(
        'The native PDF core is not built, so text cannot be extracted. '
        'Run ./scripts/build_libs.sh --only pdf and reinstall the app.',
      );
    }

    onProgress?.call('Reading ${kind.label} document…');
    final model = await ensureModel();
    final index = await AiDocumentIndex.buildAny(path, password: password);

    onProgress?.call('Indexing ${index.chunks.length} passages…');
    await index.buildEmbeddings(model);

    if (generation != _generation) throw AiException('The active document changed.');
    if (model is ToolCapableAiModel) await model.resetChat();
    if (await _fileRevision(path) != revision || generation != _generation) {
      throw AiException('The document changed during indexing. Please reopen it.');
    }
    _revision = revision;
    _index = index;
    _indexedPath = path;
    _indexedCanonical = canonical;
    _indexedPassword = password;
    return index;
  }

  void closeDocument() {
    _generation++;
    _revision = null;
    _index = null;
    _indexedPath = null;
    _indexedCanonical = null;
    _indexedPassword = '';
    final m = _model;
    if (m is ToolCapableAiModel) {
      unawaited(m.resetChat());
    }
  }

  Future<void> resetConversation() async {
    final m = _model;
    if (m is ToolCapableAiModel) {
      await m.resetChat();
    }
  }

  /// Dispose the currently loaded runtime model (for example before deleting
  /// its weights on disk).
  Future<void> unloadActiveModel() async {
    final m = _model;
    _model = null;
    if (m != null) {
      try {
        await m.dispose();
      } catch (_) {}
    }
  }

  /// Send a conversational / agentic message.
  ///
  /// When Gemma 4 E2B (or another [ToolCapableAiModel]) is loaded, streams the
  /// response while automatically invoking DocHelper's Rust-engine tools and
  /// (when [enableWebSearch] is true) internet search tools.
  ///
  /// When on the zero-weights [ExtractiveModel] fallback, routes document
  /// questions through BM25 RAG and explains how to download Gemma 4 E2B for
  /// freeform multilingual chat, editing, and web search.
  Stream<String> sendMessage(
    String userText, {
    bool enableWebSearch = false,
    Future<void>? cancelled,
    void Function(List<String> citations)? onCitations,
    void Function(AiToolRecord tool)? onToolUpdate,
    ConfirmDocumentChange? confirmEdit,
    String saveLocation = 'Downloads',
  }) async* {
    var stopped = false;
    cancelled?.then((_) => stopped = true);
    await _currentIndex();
    final turn = _generation;
    bool current() => !stopped && _generation == turn;
    final active = await ensureModel();
    if (active is ToolCapableAiModel) {
      final tools = DocHelperTools.declarations(
        enableWebSearch: enableWebSearch,
      );
      final sysPrompt = _buildAgentSystemPrompt(
        enableWebSearch: enableWebSearch,
      );
      final buffer = StringBuffer();
      await for (final event in active.chatWithTools(
        userMessage: userText,
        systemInstruction: sysPrompt,
        tools: tools,
        cancelled: cancelled,
        onToolCall: (name, args) async {
          if (!current()) return {'ok': false, 'error': 'Chat closed.'};
          final record = AiToolRecord(name: name, args: args);
          onToolUpdate?.call(record);
          final res = await DocHelperTools.execute(
            name,
            args,
            allowWebSearch: enableWebSearch,
            confirmEdit: confirmEdit,
            isCurrent: current,
            saveLocation: saveLocation,
            activeDocumentPath: _indexedPath,
            activePassword: _indexedPassword,
          );
          if (res['local_saved'] == true && current() && _indexedCanonical != null &&
              res['saved_path'] == _indexedCanonical) {
            // Rebuild on the next retrieval, after the current tool turn.
            _revision = null;
            _index = null;
          }
          record.retryPublication = res['publication'] == 'failed';
          record.ok = res['ok'] == true;
          record.summary = _summarizeToolResult(name, res);
          if (res['saved_path'] is String) {
            record.savedPath = res['saved_path'] as String;
          }
          onToolUpdate?.call(record);
          return res;
        },
      )) {
        switch (event) {
          case AiTextDelta(:final token):
            buffer.write(token);
            yield buffer.toString();
          case AiThinkingDelta() || AiToolStart() || AiToolDone():
            break;
        }
      }
      return;
    }

    // Fallback path when no neural weights are installed yet.
    if (_index != null) {
      yield* ask(
        userText,
        cancelled: cancelled,
        onCitations: onCitations,
      );
      return;
    }

    if (enableWebSearch) {
      final record = AiToolRecord(
        name: 'web_search',
        args: {'query': userText},
      );
      onToolUpdate?.call(record);
      final res = await DocHelperTools.execute(
        'web_search',
        {'query': userText, 'max_results': 5},
        allowWebSearch: true,
      );
      record.ok = res['ok'] == true;
      record.summary = _summarizeToolResult('web_search', res);
      onToolUpdate?.call(record);
      final results = (res['results'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      if (results.isNotEmpty) {
        final buf = StringBuffer('Web search results (download Gemma 4 E2B in AI models for full answers):\n\n');
        for (final r in results) {
          buf.writeln('• ${r['title']}');
          if ((r['snippet'] as String? ?? '').isNotEmpty) {
            buf.writeln('  ${r['snippet']}');
          }
          buf.writeln('  ${r['url']}\n');
        }
        yield buf.toString().trim();
        return;
      }
    }

    yield 'Download **Gemma 4 E2B** (tap the chip icon in the top-right → AI models) '
        'for multilingual chat, document editing with Rust tools, and AI-powered web search. '
        'Without a downloaded model, I can still summarize and quote any open document.';
  }

  /// Answer [question] about the open document using RAG, streaming tokens.
  Stream<String> ask(
    String question, {
    int maxPassages = 5,
    Future<void>? cancelled,
    void Function(List<String> citations)? onCitations,
  }) async* {
    final index = await _currentIndex();
    if (index == null) {
      throw AiException('Open a document before asking a question.');
    }
    final model = await ensureModel();

    final hits = await index.search(question, limit: maxPassages, model: model);
    if (hits.isEmpty) {
      onCitations?.call(const []);
      yield index.coverageWarning ?? 'I could not find anything about that in this document.';
      return;
    }
    onCitations?.call(hits.map((h) => h.chunk.citation).toList());

    final prompt = buildPrompt(
      task: 'Answer the question using only the context below. '
          'If the context does not contain the answer, say so.',
      context: _contextBlock(hits, model.descriptor.contextTokens),
      question: question,
      documentTitle: index.title,
    );

    final buffer = StringBuffer();
    if (index.coverageWarning != null) buffer.writeln('${index.coverageWarning}\n');
    await for (final token in model.generate(
      prompt,
      maxTokens: 512,
      cancelled: cancelled,
    )) {
      buffer.write(token);
      yield buffer.toString();
    }
  }

  /// Summarize the whole open document.
  Stream<String> summarize({
    int maxPassages = 12,
    Future<void>? cancelled,
    void Function(List<String> citations)? onCitations,
  }) async* {
    final index = await _currentIndex();
    if (index == null) {
      throw AiException('Open a document before summarizing it.');
    }
    final model = await ensureModel();

    final chunks = _evenlySpaced(index.chunks, maxPassages);
    final budgeted = _budgetChunks(chunks, model.descriptor.contextTokens);
    onCitations?.call(budgeted.map((c) => c.citation).toList());

    final contextText =
        budgeted.map((c) => '[${c.citation}] ${c.text}').join('\n\n');

    final prompt = model is ToolCapableAiModel
        ? 'Summarize the document "${index.title}" clearly in concise bullet '
              'points using only the excerpts below. Cite section markers in '
              'square brackets (for example [p. 1]) and reply in the same '
              'language as the document.\n\n'
              'Excerpts:\n$contextText'
        : buildPrompt(
            task:
                'Write a concise summary of the document from the context below.',
            context: contextText,
            question: '',
            documentTitle: index.title,
          );

    final buffer = StringBuffer();
    if (index.coverageWarning != null) buffer.writeln('${index.coverageWarning}\n');
    await for (final token in model.generate(
      prompt,
      maxTokens: 600,
      cancelled: cancelled,
    )) {
      buffer.write(token);
      yield buffer.toString();
    }
  }

  List<String> suggestedQuestions() {
    final index = _index;
    if (index == null) {
      return const [
        'List my recent files',
        'Create a new Word leave letter',
        'Create a monthly expense Excel sheet',
        'Translate or help draft a message in Telugu / Hindi',
      ];
    }
    return [
      'What is this document about?',
      'List the key points.',
      if (index.pageCount > 4) 'What does it conclude?',
      'Are there any dates, totals, or deadlines?',
    ];
  }

  String _buildAgentSystemPrompt({required bool enableWebSearch}) {
    final buf = StringBuffer(DocHelperTools.systemPrompt);
    if (_indexedPath != null && _index != null) {
      buf.write(
        '\n\nActive open document:\n'
        '- Path: $_indexedPath\n'
        '- Title: ${_index!.title}\n'
        '- Kind: ${_index!.kind.name}\n'
        'When the user refers to "this document" or "this file", use this path.',
      );
    }
    final warning = _index?.coverageWarning;
    if (warning != null) buf.write('\nReport this limitation when answering: $warning.');
    if (!enableWebSearch) {
      buf.write('\nWeb search is currently disabled (offline mode).');
    }
    return buf.toString();
  }

  static String _summarizeToolResult(String name, Map<String, dynamic> res) {
    if (res['ok'] != true) {
      return '${res['error'] ?? 'failed'}';
    }
    if (res['partial'] == true) {
      return 'Extracted ${res["written_count"]}, skipped ${res["skipped_count"]}';
    }
    if (res['public_path'] is String) return 'Saved to ${res["public_path"]}';
    if (res['saved_path'] is String) {
      return 'saved ${(res['saved_path'] as String).split(RegExp(r'[/\\]')).last}';
    }
    if (res['count'] is int) return '${res['count']} match(es)';
    if (res['results'] is List) {
      return '${(res['results'] as List).length} result(s)';
    }
    return 'done';
  }

  static String buildPrompt({
    required String task,
    required String context,
    required String question,
    required String documentTitle,
  }) {
    return '''
SYSTEM:
You are a careful assistant answering questions about a document titled "$documentTitle".
Use only the supplied context. Cite the section markers in square brackets.

TASK:
$task

CONTEXT:
$context

QUESTION:
$question

ANSWER:
''';
  }

  String _contextBlock(List<ScoredChunk> hits, int contextTokens) {
    final budget = (contextTokens * 4) ~/ 2;
    final buffer = StringBuffer();
    for (final hit in hits) {
      final block = '[${hit.chunk.citation}] ${hit.chunk.text}\n\n';
      if (buffer.length + block.length > budget) break;
      buffer.write(block);
    }
    return buffer.toString().trim();
  }

  static List<AiChunk> _evenlySpaced(List<AiChunk> chunks, int count) {
    if (chunks.length <= count) return chunks;
    final step = chunks.length / count;
    return [for (int i = 0; i < count; i++) chunks[(i * step).floor()]];
  }

  static List<AiChunk> _budgetChunks(List<AiChunk> chunks, int contextTokens) {
    // Reserve roughly half the context window for instructions and output so
    // non-Latin scripts (e.g. Telugu/Hindi) never overflow the KV cache.
    final budget = (contextTokens * 3) ~/ 2;
    final selected = <AiChunk>[];
    var used = 0;
    for (final chunk in chunks) {
      final len = chunk.text.length + chunk.citation.length + 5;
      if (selected.isNotEmpty && used + len > budget) break;
      selected.add(chunk);
      used += len;
    }
    return selected;
  }
}
