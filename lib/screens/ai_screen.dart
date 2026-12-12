import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../ai/doc_tools.dart';

import '../ai/ai_model.dart';
import '../ai/ai_service.dart';
import '../models/doc_kind.dart';
import '../providers/theme_provider.dart';
import '../services/document_router.dart';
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
class AiScreen extends StatefulWidget {
  const AiScreen({
    super.key,
    String? pdfPath,
    String? documentPath,
    this.password = '',
  }) : documentPath = documentPath ?? pdfPath;

  final String? documentPath;
  final String password;

  bool get hasDocument => documentPath != null && documentPath!.isNotEmpty;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  static const Color _accent = Color(0xFF7C4DFF);

  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final List<AiMessage> _messages = [];

  bool _isPreparing = true;
  bool _isGenerating = false;
  bool _webSearchEnabled = false;
  String _status = 'Starting AI…';
  String? _error;
  Completer<void>? _cancel;

  AppColors _colors = AppColors(false);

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

  Future<void> _prepare() async {
    try {
      if (widget.hasDocument) {
        await AiService.instance.openDocument(
          widget.documentPath!,
          password: widget.password,
          onProgress: (stage) {
            if (mounted) setState(() => _status = stage);
          },
        );
      } else {
        AiService.instance.closeDocument();
        await AiService.instance.ensureModel();
      }
      if (mounted) setState(() => _isPreparing = false);
    } on AiException catch (e) {
      if (mounted) {
        setState(() {
          _isPreparing = false;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isPreparing = false;
          _error = 'Could not prepare AI: $e';
        });
      }
    }
  }

  Future<void> _send(String question, {bool summarize = false}) async {
    if (_isGenerating) return;
    final trimmed = question.trim();
    if (!summarize && trimmed.isEmpty) return;

    _controller.clear();
    final answer = AiMessage(
      role: AiRole.assistant,
      text: '',
      tools: <AiToolRecord>[],
      isStreaming: true,
    );
    setState(() {
      _messages.add(
        AiMessage(
          role: AiRole.user,
          text: summarize ? 'Summarize this document' : trimmed,
        ),
      );
      _messages.add(answer);
      _isGenerating = true;
    });
    _scrollToEnd();

    final cancel = Completer<void>();
    _cancel = cancel;

    try {
      final Stream<String> stream;
      if (summarize && widget.hasDocument) {
        stream = AiService.instance.summarize(
          cancelled: cancel.future,
          onCitations: (c) => answer.citations = c,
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
          cancelled: cancel.future,
          onCitations: (c) => answer.citations = c,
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
      if (mounted) {
        setState(() {
          answer.isStreaming = false;
          _isGenerating = false;
        });
      }
      if (!cancel.isCompleted) cancel.complete();
      _cancel = null;
    }
  }

  void _stop() {
    if (!(_cancel?.isCompleted ?? true)) _cancel!.complete();
  }

  Future<void> _newChat() async {
    if (_isGenerating) _stop();
    await AiService.instance.resetConversation();
    if (mounted) {
      setState(() => _messages.clear());
    }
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load model: $e')),
        );
      }
    }
    if (mounted) setState(() {});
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
    final docKind = widget.hasDocument
        ? DocKind.ofPath(widget.documentPath!)
        : null;
    final title = docKind != null
        ? 'Ask this ${docKind.label}'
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
                ? 'Web search on (tap for offline)'
                : 'Web search off (tap to enable)',
            icon: Icon(
              _webSearchEnabled ? Icons.public_rounded : Icons.public_off_rounded,
            ),
            color: _webSearchEnabled ? _accent : _colors.textSecondary,
            onPressed: () {
              setState(() => _webSearchEnabled = !_webSearchEnabled);
            },
          ),
          if (_messages.isNotEmpty)
            IconButton(
              tooltip: 'New chat',
              icon: const Icon(Icons.refresh_rounded),
              color: _colors.textSecondary,
              onPressed: _newChat,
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
    final modeTag = _webSearchEnabled ? ' · Web search ON' : ' · Offline';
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
        if (widget.hasDocument) ...[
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
          widget.hasDocument ? 'Or ask or edit' : 'Try asking',
          style: TextStyle(color: _colors.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: 10),
        ...AiService.instance.suggestedQuestions().map(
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
                child: Text(question, style: const TextStyle(fontSize: 13.5)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMessage(AiMessage message) {
    final isUser = message.role == AiRole.user;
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
                children: [
                  for (final t in message.tools) _buildToolPill(t),
                ],
              ),
              const SizedBox(height: 8),
            ],
            SelectableText(
              message.text.isEmpty && message.isStreaming
                  ? (message.tools.isNotEmpty ? 'Running tools…' : 'Thinking…')
                  : message.text,
              style: TextStyle(
                color: isUser ? Colors.white : _colors.textPrimary,
                fontSize: 14,
                height: 1.45,
              ),
            ),
            if (message.citations.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: message.citations
                    .map(
                      (citation) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: _accent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          citation,
                          style: const TextStyle(
                            color: _accent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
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
                    Clipboard.setData(ClipboardData(text: message.text));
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
              tool.summary.isEmpty ? tool.name : '${tool.name}: ${tool.summary}',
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
                  hintText: widget.hasDocument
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
