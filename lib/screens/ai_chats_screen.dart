import 'package:flutter/material.dart';

import '../ai/ai_chat_store.dart';
import '../models/doc_kind.dart';
import '../providers/theme_provider.dart';
import '../utils/format_utils.dart';

/// The AI chats kept on this phone, the most recent first. Tapping one
/// returns it to the AI screen, which opens it again to read and carry on;
/// chats can be deleted one at a time or all at once.
class AiChatsScreen extends StatefulWidget {
  const AiChatsScreen({super.key, this.currentId, this.onCurrentDeleted});

  /// The chat the AI screen shows now, marked in the list.
  final String? currentId;

  /// Called when the chat with [currentId] is deleted here, so the AI
  /// screen can start a new one instead of saving it again.
  final VoidCallback? onCurrentDeleted;

  @override
  State<AiChatsScreen> createState() => _AiChatsScreenState();
}

class _AiChatsScreenState extends State<AiChatsScreen> {
  static const Color _accent = Color(0xFF7C4DFF);

  final AiChatStore _store = AiChatStore.instance;
  List<AiChat>? _chats;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final chats = await _store.list();
    if (mounted) setState(() => _chats = chats);
  }

  Future<bool> _confirm(String title, String message, String action) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = AppColors.of(dialogContext);
        return AlertDialog(
          backgroundColor: colors.cardBackground,
          title: Text(title, style: TextStyle(color: colors.textPrimary)),
          content: Text(message, style: TextStyle(color: colors.textSecondary)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade600,
              ),
              child: Text(action),
            ),
          ],
        );
      },
    );
    return yes == true;
  }

  Future<void> _delete(AiChat chat) async {
    if (!await _confirm(
      'Delete this chat?',
      '"${chat.title}" will be removed from this phone.',
      'Delete',
    )) {
      return;
    }
    await _store.delete(chat.id);
    if (chat.id == widget.currentId) widget.onCurrentDeleted?.call();
    if (mounted) setState(() => _chats?.remove(chat));
  }

  Future<void> _deleteAll() async {
    if (!await _confirm(
      'Delete all chats?',
      'Every chat with the AI will be removed from this phone.',
      'Delete all',
    )) {
      return;
    }
    await _store.deleteAll();
    if (widget.currentId != null) widget.onCurrentDeleted?.call();
    if (mounted) setState(() => _chats = []);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final chats = _chats;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.cardBackground,
        elevation: 0,
        iconTheme: IconThemeData(color: colors.textPrimary),
        title: Text(
          'Previous chats',
          style: TextStyle(color: colors.textPrimary, fontSize: 17),
        ),
        actions: [
          if (chats != null && chats.isNotEmpty)
            IconButton(
              tooltip: 'Delete all chats',
              icon: const Icon(Icons.delete_sweep_outlined),
              color: colors.textSecondary,
              onPressed: _deleteAll,
            ),
        ],
      ),
      body: chats == null
          ? const Center(child: CircularProgressIndicator(color: _accent))
          : chats.isEmpty
          ? _buildEmpty(colors)
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: chats.length,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, indent: 72, color: colors.divider),
              itemBuilder: (context, index) => _buildChat(chats[index], colors),
            ),
    );
  }

  Widget _buildEmpty(AppColors colors) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.forum_outlined, size: 52, color: colors.textTertiary),
          const SizedBox(height: 14),
          Text(
            'No chats yet',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Your chats with the AI are kept here, on this phone.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 13.5),
          ),
        ],
      ),
    ),
  );

  Widget _buildChat(AiChat chat, AppColors colors) {
    final document = chat.documentPath;
    final kind = document == null ? null : DocKind.ofPath(document);
    final color = kind?.color ?? _accent;
    final current = chat.id == widget.currentId;
    final subtitle = [
      if (document != null) documentDisplayName(document),
      if (current) 'Open now',
      formatLibraryDate(chat.updatedAt),
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          shape: BoxShape.circle,
        ),
        child: Icon(
          kind?.icon ?? Icons.auto_awesome_rounded,
          color: color,
          size: 21,
        ),
      ),
      title: Text(
        chat.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: colors.textPrimary, fontSize: 14.5),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: colors.textTertiary, fontSize: 12),
      ),
      trailing: IconButton(
        tooltip: 'Delete chat',
        icon: const Icon(Icons.delete_outline_rounded),
        color: colors.textTertiary,
        onPressed: () => _delete(chat),
      ),
      onTap: () => Navigator.pop(context, chat),
    );
  }
}
