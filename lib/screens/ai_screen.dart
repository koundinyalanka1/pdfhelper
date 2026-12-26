import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../ai/doc_tools.dart';

import '../ai/ai_chat_store.dart';
import '../ai/ai_model.dart';
import '../ai/ai_service.dart';
import '../ai/document_index.dart';
import '../services/pdf_core_service.dart';
import '../services/recognized_text_store.dart';
import 'pdf_viewer_screen.dart';
import 'sheet_editor_screen.dart';
import '../models/doc_kind.dart';
import '../providers/theme_provider.dart';
import '../services/document_router.dart';
import '../utils/format_utils.dart';
import '../widgets/chat_markdown.dart';
import 'ai_chats_screen.dart';
import 'ai_models_screen.dart';

/// On-device AI assistant powered by Gemma 4 E2B (LiteRT-LM) + DocHelper's
/// native Rust engines + optional keyless web search.
///
/// Works in two modes:
/// - **Document mode** (`pdfPath` / `documentPath` provided): summarizes,
///   answers questions, and edits any PDF, Word, Excel, PowerPoint, Text, or
///   Archive file.
/// - **Assistant mode** (no path): multilingual chat, document discovery,
///   creating/editing files with Rust tools, and optional internet search.
///
/// Answers are drawn as formatted text ([ChatMarkdown]). Every chat is kept
/// on the phone ([AiChatStore]); "Previous chats" lists them, and one opened
/// from there can be read and carried on.
class AiScreen extends StatefulWidget {
  const AiScreen({
    super.key,
    String? pdfPath,
    String? documentPath,
    this.password = '',
    this.visiblePage,
    this.selection,
    this.recognized,
    this.onRecognized,
    this.onPdfSource,
    this.onSheetSource,
  }) : documentPath = documentPath ?? pdfPath;

  final String? documentPath;
  final String password;
  final int? visiblePage;
  final String? selection;
  final RecognizedText? recognized;
  final ValueChanged<RecognizedText>? onRecognized;
  final void Function(int page, String quote)? onPdfSource;
  final bool Function(String range)? onSheetSource;

  bool get hasDocument => documentPath != null && documentPath!.isNotEmpty;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  static const Color _accent = Color(0xFF7C4DFF);

  final _controller = TextEditingController();
  final _scrollController = ScrollController();

  /// The document the chat is about, or null in the assistant's own chat. A
  /// chat opened again from the list can be about another document.
  late String? _documentPath = widget.hasDocument ? widget.documentPath : null;
  late String _password = widget.password;

  /// The conversation on screen, kept after every answer.
  late AiChat _chat = AiChat.start(documentPath: _documentPath);
  List<AiMessage> get _messages => _chat.messages;

  /// The model does not hold what was said before: the chat was opened
  /// again, or the model or its tools changed. The next message takes a
  /// recap of it along ([AiService.withRecap]).
  bool _needsRecap = false;

  /// A note above the chat: a reopened chat's document could not be opened.
  String? _notice;

  bool _isPreparing = true;
  bool _isGenerating = false;
  bool _webSearchEnabled = false;
  String _status = 'Starting AI…';
  String? _error;
  bool _needsOcr = false;
  bool _explainedSelection = false;
  late RecognizedText? _recognized = widget.recognized;
  bool get _originalDocument => _documentPath == widget.documentPath;
  Completer<void>? _cancel;

  AppColors _colors = AppColors(false);

  bool get _hasDocument => _documentPath != null;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _stop();
    _controller.dispose();
    _scrollController.dispose();
    AiService.instance.closeDocument();
    super.dispose();
  }

  /// Load the model, and the document when the chat is about one. Called
  /// with [_isPreparing] already set.
  Future<void> _prepare({bool force = false}) async {
    final path = _documentPath;
    try {
      if (path != null) {
        await AiService.instance.openDocument(
          path,
          password: _password,
          recognized: _recognized,
          force: force,
          onProgress: (stage) {
            if (mounted) setState(() => _status = stage);
          },
        );
      } else {
        AiService.instance.closeDocument();
        await AiService.instance.ensureModel();
      }
      if (!mounted) return;
      setState(() => _isPreparing = false);
      if (!_explainedSelection &&
          _originalDocument &&
          widget.selection?.isNotEmpty == true) {
        _explainedSelection = true;
        await _send('Explain this selection.');
      }
    } catch (e) {
      if (!mounted) return;
      if (e is ScanNeedsText) {
        setState(() {
          _needsOcr = true;
          _isPreparing = false;
          _error = e.message;
        });
        return;
      }
      if (path != null && _messages.isNotEmpty) {
        // A chat opened again stays readable, and goes on without its
        // document: moved, deleted, or locked with a password (passwords
        // are never kept).
        setState(() {
          _documentPath = null;
          _notice =
              'Could not open ${documentDisplayName(path)}, so this chat goes '
              'on without it.';
        });
        await _prepare();
        return;
      }
      setState(() {
        _isPreparing = false;
        _error = e is AiException ? e.message : 'Could not prepare AI: $e';
      });
    }
  }

  Future<void> _recognizeForChat() async {
    final path = _documentPath;
    if (_isPreparing || path == null) return;
    setState(() {
      _isPreparing = true;
      _status = 'Recognizing text…';
    });
    try {
      final pages = await PdfCoreService.recognizeText(
        path,
        password: _password,
        isCancelled: () => !mounted || _documentPath != path,
        onProgress: (done, total) {
          if (mounted) {
            setState(() => _status = 'Recognizing text · $done / $total');
          }
        },
      );
      if (!mounted || _documentPath != path) return;
      final found = RecognizedText(
        pages: {
          for (final page in pages)
            if (page.layout?.hasText == true) page.page - 1: page,
        },
        skipped: {
          for (final page in pages)
            if (page.layout?.hasText != true) page.page - 1,
        },
      );
      if (found.pages.isEmpty) {
        throw AiException('No readable printed text was found.');
      }
      _recognized = found;
      if (_originalDocument) widget.onRecognized?.call(found);
      setState(() {
        _error = null;
        _needsOcr = false;
      });
      await _prepare();
    } catch (e) {
      if (mounted && _documentPath == path) {
        setState(() {
          _isPreparing = false;
          _error = e is AiException
              ? e.message
              : 'Could not recognize text: $e';
        });
      }
    }
  }

  Future<void> _send(String question, {bool summarize = false}) async {
    if (_isGenerating || _isPreparing) return;
    final trimmed = question.trim();
    if (!summarize && trimmed.isEmpty) return;

    final chat = _chat;
    final previousQuestion = chat.messages
        .where((turn) => turn.role == AiRole.user)
        .lastOrNull?.text;
    final earlier = _needsRecap
        ? List<AiMessage>.of(chat.messages)
        : const <AiMessage>[];
    // A summary is written outside the model's chat, so the chat does not
    // know it: the question after it takes a recap along.
    _needsRecap = summarize;

    _controller.clear();
    final answer = AiMessage(
      role: AiRole.assistant,
      text: '',
      tools: <AiToolRecord>[],
      isStreaming: true,
      persistQuotes: _password.isEmpty,
    );
    setState(() {
      chat.messages.add(
        AiMessage(
          role: AiRole.user,
          text: summarize ? 'Summarize this document' : trimmed,
        ),
      );
      chat.messages.add(answer);
      chat.updatedAt = DateTime.now();
      _isGenerating = true;
    });
    _scrollToEnd();

    final cancel = Completer<void>();
    _cancel = cancel;

    try {
      final Stream<String> stream;
      if (summarize && _hasDocument) {
        stream = AiService.instance.summarize(
          cancelled: cancel.future,
          onCitations: (c) => answer.citations = c,
          onQuotes: (q) => answer.quotes = q,
        );
      } else {
        stream = AiService.instance.sendMessage(
          trimmed,
          enableWebSearch: _webSearchEnabled,
          saveLocation: context.read<ThemeProvider>().saveLocation,
          confirmEdit: (change) async {
            if (!mounted || cancel.isCompleted) return false;
            final approved = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(change.createsCopy ? 'Save a copy?' : 'Change this file?'),
                content: SingleChildScrollView(
                  child: SelectableText([
                    change.path,
                    if (change.createsCopy) 'New file\n${change.destination}',
                    change.action.replaceAll('_', ' '),
                    change.details,
                  ].join('\n\n')),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Apply changes')),
                ],
              ),
            );
            return mounted && !cancel.isCompleted && approved == true;
          },
          earlier: earlier,
          previousQuestion: previousQuestion,
          visiblePage: _originalDocument ? widget.visiblePage : null,
          selection: _originalDocument ? widget.selection : null,
          cancelled: cancel.future,
          onCitations: (c) => answer.citations = c,
          onQuotes: (q) => answer.quotes = q,
          onToolUpdate: (tool) {
            if (!mounted) return;
            setState(() {
              if (!answer.tools.contains(tool)) {
                answer.tools = [...answer.tools, tool];
              }
            });
            _scrollToEnd();
          },
        );
      }

      await for (final text in stream) {
        if (!mounted) return;
        setState(() => answer.text = text);
        _scrollToEnd();
      }
    } on AiException catch (e) {
      answer.text = e.message;
    } catch (e) {
      answer.text = 'Something went wrong: $e';
    } finally {
      answer.isStreaming = false;
      chat.updatedAt = DateTime.now();
      if (mounted) setState(() => _isGenerating = false);
      if (!cancel.isCompleted) cancel.complete();
      if (identical(_cancel, cancel)) _cancel = null;
      // Kept as far as it got, even when the screen closed mid-answer.
      unawaited(AiChatStore.instance.save(chat));
    }
  }

  void _stop() {
    if (!(_cancel?.isCompleted ?? true)) _cancel!.complete();
  }

  Future<void> _newChat() async {
    if (_isGenerating) _stop();
    await AiService.instance.resetConversation();
    if (!mounted) return;
    setState(() {
      _chat = AiChat.start(documentPath: _documentPath);
      _needsRecap = false;
      _notice = null;
    });
  }

  Future<void> _openChats() async {
    var deletedOnScreen = false;
    final picked = await Navigator.push<AiChat>(
      context,
      MaterialPageRoute(
        builder: (_) => AiChatsScreen(
          currentId: _chat.id,
          onCurrentDeleted: () => deletedOnScreen = true,
        ),
      ),
    );
    if (!mounted) return;
    if (picked != null) {
      await _loadChat(picked);
    } else if (deletedOnScreen) {
      await _newChat();
    }
  }

  /// Show [chat] to read and carry on, with its document when it has one.
  Future<void> _loadChat(AiChat chat) async {
    if (_isGenerating) _stop();
    await AiService.instance.resetConversation();
    if (!mounted) return;
    final path = chat.documentPath;
    final sameDocument = path == _documentPath;
    setState(() {
      _chat = chat;
      _needsRecap = chat.messages.isNotEmpty;
      _notice = null;
      if (!sameDocument) {
        _documentPath = path;
        _recognized = _originalDocument ? widget.recognized : null;
        _needsOcr = false;
        // Passwords are never kept; only this screen's own document has one.
        _password = path == widget.documentPath ? widget.password : '';
        _isPreparing = true;
        _error = null;
        _status = 'Starting AI…';
      }
    });
    if (!sameDocument) await _prepare();
    _scrollToEnd();
  }

  Future<void> _openModels() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AiModelsScreen()),
    );
    try {
      await AiService.instance.ensureModel(reload: true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not load model: $e')));
      }
    }
    // A model loaded afresh starts without the conversation.
    if (mounted) setState(() => _needsRecap = _messages.isNotEmpty);
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    _colors = AppColors.of(context);
    final path = _documentPath;
    final title = path != null
        ? 'Ask this ${DocKind.ofPath(path).label}'
        : 'DocHelper AI';

    return Scaffold(
      backgroundColor: _colors.background,
      appBar: AppBar(
        backgroundColor: _colors.cardBackground,
        elevation: 0,
        iconTheme: IconThemeData(color: _colors.textPrimary),
        title: Text(
          title,
          style: TextStyle(color: _colors.textPrimary, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: _webSearchEnabled
                ? 'Web search on (tap to stay local)'
                : 'Web search off (tap to enable)',
            icon: Icon(
              _webSearchEnabled
                  ? Icons.public_rounded
                  : Icons.public_off_rounded,
            ),
            color: _webSearchEnabled ? _accent : _colors.textSecondary,
            onPressed: () {
              setState(() {
                _webSearchEnabled = !_webSearchEnabled;
                // Other tools mean a new session for the model.
                _needsRecap = _messages.isNotEmpty;
              });
            },
          ),
          if (_messages.isNotEmpty)
            IconButton(
              tooltip: 'New chat',
              icon: const Icon(Icons.add_comment_outlined),
              color: _colors.textSecondary,
              onPressed: _newChat,
            ),
          IconButton(
            tooltip: 'Previous chats',
            icon: const Icon(Icons.history_rounded),
            color: _colors.textSecondary,
            onPressed: _openChats,
          ),
          IconButton(
            tooltip: 'AI model',
            icon: const Icon(Icons.memory_rounded),
            color: _colors.textSecondary,
            onPressed: _openModels,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_isPreparing && _error == null) _buildModelBanner(),
          if (_notice case final notice?) _buildNotice(notice),
          Expanded(child: _buildBody()),
          if (_error == null) _buildComposer(),
        ],
      ),
    );
  }

  Widget _buildModelBanner() {
    final service = AiService.instance;
    final index = service.index;
    final fallback = service.isUsingFallbackModel;
    final modeTag = _webSearchEnabled ? ' · Web search ON' : ' · Local';
    return InkWell(
      onTap: fallback ? _openModels : null,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: (fallback ? Colors.orange : _accent).withValues(alpha: 0.1),
        child: Row(
          children: [
            Icon(
              fallback ? Icons.download_rounded : Icons.memory_rounded,
              size: 15,
              color: fallback ? Colors.orange : _accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                fallback
                    ? 'Built-in fallback active — tap to download Gemma 4 E2B '
                          'for multilingual chat & document editing$modeTag'
                    : '${service.model.descriptor.name}'
                          '${index != null ? ' · ${index.chunks.length} passages' : ''}'
                          '$modeTag',
                style: TextStyle(
                  fontSize: 11.5,
                  color: fallback ? Colors.orange.shade800 : _accent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNotice(String notice) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      color: _colors.cardBackground,
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: _colors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              notice,
              style: TextStyle(color: _colors.textSecondary, fontSize: 12.5),
            ),
          ),
          IconButton(
            tooltip: 'Dismiss',
            icon: const Icon(Icons.close_rounded, size: 18),
            color: _colors.textTertiary,
            onPressed: () => setState(() => _notice = null),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isPreparing) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: _accent),
            const SizedBox(height: 16),
            Text(_status, style: TextStyle(color: _colors.textSecondary)),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 56,
                color: _colors.textTertiary,
              ),
              const SizedBox(height: 16),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: _colors.textSecondary, fontSize: 14),
              ),
              if (_needsOcr)
                FilledButton(
                  onPressed: _recognizeForChat,
                  child: const Text('Recognize text and ask'),
                ),
            ],
          ),
        ),
      );
    }
    if (_messages.isEmpty) return _buildSuggestions();

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      itemCount: _messages.length,
      itemBuilder: (context, index) => _buildMessage(_messages[index]),
    );
  }

  Widget _buildSuggestions() {
    final index = AiService.instance.index;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 12),
        Center(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.auto_awesome_rounded,
              color: _accent,
              size: 30,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          index?.title ?? 'DocHelper AI Assistant',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: _colors.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          index != null
              ? '${index.pageCount} sections · ${index.chunks.length} passages · '
                    'powered by Gemma 4 & Rust engines'
              : 'Chat in any language, summarize & edit documents, or enable web search',
          textAlign: TextAlign.center,
          style: TextStyle(color: _colors.textTertiary, fontSize: 12.5),
        ),
        const SizedBox(height: 24),
        if (_hasDocument) ...[
          FilledButton.icon(
            onPressed: () => _send('', summarize: true),
            icon: const Icon(Icons.summarize_rounded, size: 18),
            label: const Text('Summarize the document'),
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              minimumSize: const Size.fromHeight(46),
            ),
          ),
          const SizedBox(height: 20),
        ],
        Text(
          _hasDocument ? 'Or ask or edit' : 'Try asking',
          style: TextStyle(color: _colors.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: 10),
        ...AiService.instance
            .suggestedQuestions(
              hasSelection:
                  _originalDocument && (widget.selection?.isNotEmpty ?? false),
            )
            .map(
              (question) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton(
                  onPressed: () => _send(question),
                  style: OutlinedButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    foregroundColor: _colors.textPrimary,
                    side: BorderSide(color: _colors.divider),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      question,
                      style: const TextStyle(fontSize: 13.5),
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }

  Future<void> _openCitation(String label, String quote) async {
    final path = _documentPath;
    if (path == null) return;
    final kind = DocKind.ofPath(path);
    if (kind == DocKind.pdf) {
      final match = RegExp(r'^pp?\. (\d+)').firstMatch(label);
      final page = int.tryParse(match?.group(1) ?? '');
      if (page != null) {
        if (_originalDocument && widget.onPdfSource != null) {
          Navigator.pop(context);
          widget.onPdfSource!(page, quote);
        } else {
          await Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => PdfViewerScreen(
                pdfPath: path,
                password: _password,
                sourcePage: page,
                sourceQuote: quote,
                sourceText: _recognized,
              ),
            ),
          );
        }
        return;
      }
    }
    if (kind == DocKind.sheet && label.contains('!')) {
      if (_originalDocument && widget.onSheetSource?.call(label) == true) {
        Navigator.pop(context);
        return;
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => SheetEditorScreen(path: path, sourceRange: label),
        ),
      );
      if (mounted) {
        setState(() => _isPreparing = true);
        _needsRecap = _messages.isNotEmpty;
        await _prepare(force: true);
      }
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: quote.isEmpty ? null : SelectableText(quote),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              DocumentRouter.open(context, path);
            },
            child: const Text('Open document'),
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(AiMessage message) {
    final isUser = message.role == AiRole.user;
    final Widget text;
    if (isUser) {
      // What was typed is shown as typed: a "*" there is not formatting.
      text = SelectableText(
        message.text,
        style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.45),
      );
    } else if (message.text.isEmpty) {
      text = Text(
        message.isStreaming
            ? (message.tools.isNotEmpty ? 'Running tools…' : 'Thinking…')
            : 'Stopped before answering.',
        style: TextStyle(
          color: _colors.textSecondary,
          fontSize: 14,
          height: 1.45,
          fontStyle: message.isStreaming ? null : FontStyle.italic,
        ),
      );
    } else {
      text = SelectionArea(
        child: ChatMarkdown(
          message.text,
          color: _colors.textPrimary,
          dark: _colors.isDark,
        ),
      );
    }
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isUser ? _accent : _colors.cardBackground,
          borderRadius: BorderRadius.circular(16).copyWith(
            bottomRight: isUser ? const Radius.circular(4) : null,
            bottomLeft: isUser ? null : const Radius.circular(4),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isUser && message.tools.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [for (final t in message.tools) _buildToolPill(t)],
              ),
              const SizedBox(height: 8),
            ],
            text,
            if (message.citations.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: message.citations
                    .map(
                      (citation) => ActionChip(
                        label: Text(citation),
                        onPressed: _isGenerating ? null : () => _openCitation(
                          citation, message.quotes[citation] ?? '',
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
            if (!isUser && !message.isStreaming && message.text.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  tooltip: 'Copy',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () {
                    // Plain text, without the Markdown's # and **, for
                    // pasting into a message or a letter.
                    Clipboard.setData(
                      ClipboardData(text: ChatMarkdown.plainText(message.text)),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Answer copied')),
                    );
                  },
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 15,
                    color: _colors.textTertiary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolPill(AiToolRecord tool) {
    final running = tool.ok == null;
    final ok = tool.ok == true;
    final savedPath = ok ? tool.savedPath : null;
    final color = running
        ? _accent
        : (ok ? Colors.green.shade600 : Colors.red.shade600);
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            running
                ? Icons.build_rounded
                : (ok ? Icons.check_circle_outline : Icons.error_outline),
            size: 12,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              tool.summary.isEmpty
                  ? tool.name
                  : '${tool.name}: ${tool.summary}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (savedPath != null && savedPath.isNotEmpty) ...[
            const SizedBox(width: 4),
            Icon(Icons.open_in_new_rounded, size: 12, color: color),
          ],
        ],
      ),
    );
    if (tool.retryPublication && tool.savedPath != null) {
      return TextButton.icon(
        icon: const Icon(Icons.refresh),
        label: const Text('Saved locally · Retry public copy'),
        onPressed: () async {
          setState(() {
            tool.retryPublication = false;
            tool.ok = null;
            tool.summary = 'Saving public copy…';
          });
          final result = await DocHelperTools.publishSavedFile(
            tool.savedPath!, context.read<ThemeProvider>().saveLocation,
          );
          if (!mounted) return;
          setState(() {
            tool.ok = result['ok'] == true;
            tool.retryPublication = tool.ok != true;
            tool.summary = (result['message'] ?? result['error']).toString();
          });
        },
      );
    }
    if (savedPath == null || savedPath.isEmpty) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => DocumentRouter.open(context, savedPath),
        child: pill,
      ),
    );
  }

  Widget _buildComposer() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      color: _colors.cardBackground,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                enabled: !_isPreparing && _error == null,
                textInputAction: TextInputAction.send,
                onSubmitted: _send,
                minLines: 1,
                maxLines: 4,
                style: TextStyle(color: _colors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  hintText: _hasDocument
                      ? 'Ask or edit this document…'
                      : 'Ask anything, edit a file, or search the web…',
                  hintStyle: TextStyle(color: _colors.textTertiary),
                  filled: true,
                  fillColor: _colors.background,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: _isGenerating ? 'Stop' : 'Send',
              onPressed: _isPreparing
                  ? null
                  : _isGenerating
                  ? _stop
                  : () => _send(_controller.text),
              style: IconButton.styleFrom(backgroundColor: _accent),
              icon: Icon(
                _isGenerating ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
