import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:open_file/open_file.dart';
import 'package:share_plus/share_plus.dart';

import '../models/doc_kind.dart';
import '../providers/theme_provider.dart';
import '../screens/archive_screen.dart';
import '../screens/document_editor_screen.dart';
import '../screens/image_viewer_screen.dart';
import '../screens/pdf_viewer_screen.dart';
import '../screens/sheet_editor_screen.dart';
import '../screens/slide_editor_screen.dart';
import '../screens/text_editor_screen.dart';
import '../utils/format_utils.dart';
import 'ads_service.dart';
import 'analytics_service.dart';

/// Picks the screen for a document by its kind, so every way into a file
/// (Files, "Open with", recent lists) opens it the same way.
class DocumentRouter {
  DocumentRouter._();

  /// The screen that opens [path], or null when DocHelper cannot open its
  /// kind or format yet (7-Zip and RAR archives, for example).
  static Widget? screenFor(
    String path, {
    String? title,
    String password = '',
    DocKind? kindOverride,
  }) {
    final name = title ?? documentDisplayName(path);
    final kind = kindOverride ?? (DocKind.canOpenPath(path) ? DocKind.ofPath(path) : null);
    if (kind == null || !kind.canOpen) return null;
    return switch (kind) {
      DocKind.pdf => PdfViewerScreen(
        pdfPath: path,
        title: name,
        password: password,
      ),
      DocKind.text => TextEditorScreen(path: path, title: name),
      DocKind.sheet => SheetEditorScreen(path: path, title: name),
      DocKind.word => DocumentEditorScreen(path: path, title: name),
      DocKind.slides => SlideEditorScreen(path: path, title: name),
      DocKind.image => ImageViewerScreen(path: path, title: name),
      DocKind.archive => ArchiveScreen(path: path, title: name),
      DocKind.other => null,
    };
  }

  /// Markup extensions whose content may actually be an Office document
  /// (Excel HTML, SpreadsheetML 2003, Word HTML/XML, flat OpenDocument).
  static const Set<String> _sniffableMarkupExtensions = {
    'html',
    'htm',
    'xhtml',
    'xml',
    'mht',
    'mhtml',
  };

  /// Archives we recognise by extension as unsupported, so they are not
  /// misrouted when inspecting content.
  static const Set<String> _unsupportedExtensions = {'7z', 'rar'};

  static List<int>? _readHeadSync(String path) {
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final raf = file.openSync();
      try {
        return raf.readSync(16 * 1024);
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return null;
    }
  }

  static DocKind? _kindFromHead(String path, List<int>? head) {
    final ext = DocKind.extensionOf(path);
    if (_unsupportedExtensions.contains(ext)) return null;
    final canByExt = DocKind.canOpenPath(path);
    final byExt = DocKind.ofPath(path);
    if (canByExt && !_sniffableMarkupExtensions.contains(ext)) return byExt;
    if (head != null && head.isNotEmpty) {
      final sniffed = DocKind.sniff(head, name: path);
      if (sniffed != null && sniffed.canOpen) {
        // For HTML/XML/MHTML, only override Text when content explicitly
        // identifies an Office document (Excel HTML, Word HTML/XML, flat ODF).
        if (!canByExt ||
            sniffed == DocKind.sheet ||
            sniffed == DocKind.word ||
            sniffed == DocKind.slides) {
          return sniffed;
        }
      }
      if (!canByExt && ext.isEmpty && DocKind.looksLikePlainText(head)) {
        return DocKind.text;
      }
    }
    return canByExt ? byExt : null;
  }

  /// Resolves the best screen kind for [path], peeking at the file's header
  /// for extensionless/unknown files and Office HTML/XML exports.
  static Future<DocKind?> resolveKind(String path) async {
    final ext = DocKind.extensionOf(path);
    if (_unsupportedExtensions.contains(ext)) return null;
    // Keynote shares its extension with private keys. Only accept a package.
    if (ext == 'key') {
      final head = _readHeadSync(path);
      return head != null && head.length >= 4 &&
              head[0] == 0x50 && head[1] == 0x4b &&
              head[2] == 3 && head[3] == 4
          ? DocKind.archive
          : null;
    }
    final canByExt = DocKind.canOpenPath(path);
    if (canByExt && !_sniffableMarkupExtensions.contains(ext)) {
      return DocKind.ofPath(path);
    }
    return _kindFromHead(path, _readHeadSync(path));
  }

  /// Open [path] on top of the current route. Kinds without a screen get a
  /// sheet offering another app instead.
  static Future<void> open(
    BuildContext context,
    String path, {
    String? title,
    String password = '',
  }) async {
    final resolved = await resolveKind(path);
    if (!context.mounted) return;
    final kind = resolved ?? DocKind.ofPath(path);
    final ext = DocKind.extensionOf(path);
    unawaited(
      AnalyticsService.instance.logDocOpened(
        kind: kind,
        extension: ext,
      ),
    );

    final screen = resolved == null
        ? null
        : screenFor(path, title: title, password: password, kindOverride: resolved);
    if (screen == null) {
      await showUnsupportedFileSheet(context, path);
      return;
    }
    await AdsService.instance.operationCompleted(
      PdfOperation.view,
      canPresent: () =>
          context.mounted && (ModalRoute.of(context)?.isCurrent ?? false),
    );
    if (!context.mounted) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
  }
}

/// Explains that DocHelper cannot open this kind of file yet, and offers to
/// open it in another app or share it.
Future<void> showUnsupportedFileSheet(BuildContext context, String path) {
  final kind = DocKind.ofPath(path);
  final name = documentDisplayName(path);
  return showModalBottomSheet<void>(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _UnsupportedFileSheet(
      kind: kind,
      name: name,
      path: path,
      outerContext: context,
    ),
  );
}

class _UnsupportedFileSheet extends StatelessWidget {
  const _UnsupportedFileSheet({
    required this.kind,
    required this.name,
    required this.path,
    required this.outerContext,
  });

  final DocKind kind;
  final String name;
  final String path;

  /// For messages after the sheet has closed.
  final BuildContext outerContext;

  @override
  Widget build(BuildContext ctx) {
    // Read in build: AppColors.of listens, which is only allowed here.
    final colors = AppColors.of(ctx);
    final context = outerContext;
    return ColoredBox(
      color: colors.cardBackground,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(kind.icon, color: kind.color, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                kind == DocKind.other
                    ? 'DocHelper cannot open this kind of file.'
                    : kind.canOpen
                    ? 'DocHelper cannot open this ${_formatName(kind)} format '
                          '(.${DocKind.extensionOf(path)}) yet. Until then, you '
                          'can open it in another app or share it.'
                    : 'Opening ${kind.label} files in DocHelper is coming soon. '
                          'Until then, you can open it in another app or '
                          'share it.',
                style: TextStyle(color: colors.textSecondary, fontSize: 14),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: const Text('Open with another app'),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    final result = await OpenFile.open(
                      path,
                      type: DocKind.mimeTypeOf(path),
                    );
                    if (result.type != ResultType.done && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            result.type == ResultType.noAppToOpen
                                ? 'No app on this phone can open $name.'
                                : 'Could not open $name: ${result.message}',
                          ),
                        ),
                      );
                    }
                  },
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.share_rounded),
                  label: const Text('Share'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    SharePlus.instance.share(
                      ShareParams(
                        files: [
                          XFile(path, mimeType: DocKind.mimeTypeOf(path)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How the sheet names a kind's formats: by product for Office and PDF
/// ("this Excel format"), as a common noun otherwise ("this archive
/// format").
String _formatName(DocKind kind) => switch (kind) {
  DocKind.text || DocKind.image || DocKind.archive => kind.label.toLowerCase(),
  _ => kind.label,
};

/// A whole screen saying DocHelper cannot open a document yet, for when one
/// arrives from another app with no other screen to show it on.
class UnsupportedDocumentScreen extends StatelessWidget {
  const UnsupportedDocumentScreen({super.key, required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final kind = DocKind.ofPath(path);
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.cardBackground,
        foregroundColor: colors.textPrimary,
        title: Text(documentDisplayName(path)),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(kind.icon, size: 64, color: kind.color),
              const SizedBox(height: 16),
              FilledButton.icon(
                icon: const Icon(Icons.more_horiz_rounded),
                label: const Text('What can I do with this file?'),
                onPressed: () => showUnsupportedFileSheet(context, path),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The screen for a document handed over by another app.
Widget externalDocumentScreen(String path) {
  final ext = DocKind.extensionOf(path);
  final needsSniff =
      !DocKind.canOpenPath(path) ||
      DocumentRouter._sniffableMarkupExtensions.contains(ext);
  final resolved = needsSniff
      ? DocumentRouter._kindFromHead(path, DocumentRouter._readHeadSync(path))
      : (DocKind.canOpenPath(path) ? DocKind.ofPath(path) : null);
  final kind = resolved ?? DocKind.ofPath(path);
  unawaited(
    AnalyticsService.instance.logDocOpened(
      kind: kind,
      extension: ext,
    ),
  );
  return (resolved == null
          ? null
          : DocumentRouter.screenFor(path, kindOverride: resolved)) ??
      UnsupportedDocumentScreen(path: path);
}
