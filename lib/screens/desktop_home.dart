import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/doc_kind.dart';
import '../models/office_template.dart';
import '../providers/theme_provider.dart';
import '../services/desktop_files.dart';
import '../services/document_router.dart';
import '../services/recent_files_service.dart';
import '../utils/format_utils.dart';
import '../widgets/desktop_shortcuts.dart';
import '../widgets/library_workspace.dart';
import 'backups_screen.dart';
import 'document_editor_screen.dart';
import 'sheet_editor_screen.dart';
import 'slide_editor_screen.dart';
import 'tools_screen.dart';

/// Desktop opens only files the user selects. Never run a storage sweep over
/// the user's home directory.
class DesktopHome extends StatefulWidget {
  const DesktopHome({
    super.key,
    required this.files,
    this.arguments = const [],
  });
  final DesktopFiles files;
  final List<String> arguments;

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

enum _Section { recent, starred, tools }

class _DesktopHomeState extends State<DesktopHome> {
  final _pending = Queue<String>();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scaffold = GlobalKey<ScaffoldState>();
  late final AppLifecycleListener _lifecycle;
  _Section _section = _Section.recent;
  List<String> _recent = [];
  Set<String> _stars = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onExitRequested: _exit);
    if (Platform.isMacOS) {
      DesktopFiles.channel.setMethodCallHandler((call) async {
        if (call.method == 'filesReady') await _takeFinderFiles();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refresh());
      _enqueue(widget.arguments);
      if (Platform.isMacOS) unawaited(_takeFinderFiles());
    });
  }

  Future<AppExitResponse> _exit() async {
    final navigator = Navigator.of(context);
    if (!navigator.canPop()) {
      return _busy ? AppExitResponse.cancel : AppExitResponse.exit;
    }
    // Respect PopScope, including the editor's save/discard prompt.
    await navigator.maybePop();
    return navigator.canPop() ? AppExitResponse.cancel : AppExitResponse.exit;
  }

  @override
  void dispose() {
    if (Platform.isMacOS) DesktopFiles.channel.setMethodCallHandler(null);
    _lifecycle.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _takeFinderFiles() async {
    try {
      final files = await DesktopFiles.channel.invokeListMethod<String>(
        'takeFiles',
      );
      if (mounted && files != null) _enqueue(files);
    } on MissingPluginException {
      // The Flutter widget test runner has no macOS application delegate.
    }
  }

  Future<void> _refresh() async {
    final recent = await RecentFilesService.recents();
    final stars = await RecentFilesService.starred();
    if (mounted) {
      setState(() {
        _recent = recent;
        _stars = stars;
      });
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _enqueue(Iterable<String> arguments) {
    for (final arg in arguments) {
      final path = DesktopFiles.localPath(arg);
      if (path != null && !_pending.contains(path)) _pending.add(path);
    }
    if (_pending.isEmpty) return;
    if (_busy) {
      _notice('The next file will open when you return to Files.');
    } else {
      unawaited(_run());
    }
  }

  // Serialized native panels and document routes. A second Finder event
  // must not replace an editor containing unsaved changes.
  Future<void> _run([Future<void> Function()? action]) async {
    if (_busy) return;
    _busy = true;
    try {
      try {
        await action?.call();
      } catch (_) {
        _notice(
          'Could not complete that action. Check file access and try again.',
        );
      }
      while (mounted && _pending.isNotEmpty) {
        final path = _pending.removeFirst();
        try {
          if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
            _notice(
              'Cannot read ${documentDisplayName(path)}. Choose the file again with Open file.',
            );
            continue;
          }
          if (await DocumentRouter.resolveKind(path) != null) {
            await RecentFilesService.markOpened(path);
          }
          if (mounted) await DocumentRouter.open(context, path);
        } catch (_) {
          _notice('Could not open ${documentDisplayName(path)}.');
        }
      }
    } finally {
      _busy = false;
      if (mounted) await _refresh();
    }
  }

  Future<void> _pick() async {
    final path = await widget.files.open();
    if (path != null) _pending.add(path);
  }

  Future<void> _route(Widget screen) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => screen));
  }

  Future<void> _templates() async {
    final value = await Navigator.of(context).push<OfficeTemplate>(
      MaterialPageRoute(builder: (_) => const TemplateGallery()),
    );
    if (value != null && mounted) await _create(value.kind, value);
  }

  Future<void> _formats() async {
    final open = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const FormatGuide()));
    if (mounted && open == true) await _pick();
  }

  Future<void> _create(DocKind kind, [OfficeTemplate? template]) async {
    final name = template?.label ?? 'Untitled';
    switch (kind) {
      case DocKind.word:
        await _route(
          DocumentEditorScreen(
            path: '$name.docx',
            isNew: true,
            template: template,
          ),
        );
      case DocKind.sheet:
        await _route(
          SheetEditorScreen(
            path: '$name.xlsx',
            isNew: true,
            template: template,
          ),
        );
      case DocKind.slides:
        await _route(
          SlideEditorScreen(
            path: '$name.pptx',
            isNew: true,
            template: template,
          ),
        );
      case DocKind.text:
        try {
          final path = await widget.files.newPath('$name.txt');
          if (path != null) {
            await File(path).create(exclusive: true);
            _pending.add(path);
          }
        } on DesktopSaveException catch (e) {
          _notice(e.message);
        }
      default:
        break;
    }
  }

  void _change(_Section section) {
    _search.clear();
    setState(() => _section = section);
  }

  Widget _sidebar(bool drawer, ThemeProvider theme) {
    Widget item(
      String label,
      IconData icon,
      VoidCallback onTap, [
      _Section? section,
    ]) {
      final selected = _section == section;
      return ListTile(
        selected: selected,
        selectedTileColor: Colors.white.withValues(alpha: 0.12),
        selectedColor: Colors.white,
        textColor: const Color(0xffced9ee),
        iconColor: const Color(0xffced9ee),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: Icon(icon, size: 21),
        title: Text(label),
        onTap: () {
          if (drawer) _scaffold.currentState?.closeDrawer();
          onTap();
        },
      );
    }

    return Material(
      color: const Color(0xff102442),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 24, 14, 18),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 4, 0, 28),
              child: Row(
                children: [
                  Icon(
                    Icons.auto_stories_rounded,
                    color: Color(0xff91e5db),
                    size: 29,
                  ),
                  SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      'DocHelper',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 21,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xffb6eee5),
                foregroundColor: const Color(0xff103234),
                minimumSize: const Size(0, 48),
              ),
              icon: const Icon(Icons.folder_open_rounded),
              onPressed: () {
                if (drawer) _scaffold.currentState?.closeDrawer();
                _run(_pick);
              },
              label: const Text('Open file'),
            ),
            const SizedBox(height: 24),
            item(
              'Recent',
              Icons.history,
              () => _change(_Section.recent),
              _Section.recent,
            ),
            item(
              'Starred',
              Icons.star_outline_rounded,
              () => _change(_Section.starred),
              _Section.starred,
            ),
            item('Templates', Icons.dashboard_outlined, () => _run(_templates)),
            item(
              'PDF tools',
              Icons.picture_as_pdf_outlined,
              () => _change(_Section.tools),
              _Section.tools,
            ),
            const Divider(height: 40, color: Color(0xff364a67)),
            item('Formats', Icons.menu_book_outlined, () => _run(_formats)),
            item(
              'Backups',
              Icons.restore,
              () => _run(() => _route(const BackupsScreen())),
            ),
            item(
              theme.isDarkMode ? 'Light theme' : 'Dark theme',
              theme.isDarkMode
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
              () => theme.toggleTheme(!theme.isDarkMode),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 28, 8, 0),
              child: Text(
                Platform.isMacOS
                    ? '⌘O   Open      ⌘S   Save'
                    : 'Ctrl+O   Open     Ctrl+S   Save',
                style: const TextStyle(color: Color(0xffb1c2d8), fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _newFile(DocKind kind, String name, String extension, double width) {
    final colors = AppColors.of(context);
    return SizedBox(
      width: width,
      child: Material(
        color: colors.cardBackground,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: colors.divider),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _run(() => _create(kind)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: kind.color.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Icon(kind.icon, color: kind.color),
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      Icons.add_rounded,
                      color: colors.textSecondary,
                      size: 19,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  extension,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _files(double space) {
    final colors = AppColors.of(context);
    final pad = space >= 640 ? 36.0 : 16.0;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final available = space - 2 * pad;
    final cols = available >= 680 * scale
        ? 4
        : available >= 330 * scale
        ? 2
        : 1;
    final width = ((available - 12 * (cols - 1)) / cols).clamp(
      0.0,
      double.infinity,
    );
    final query = _search.text.trim().toLowerCase();
    final recent = _section == _Section.recent;
    final paths = (recent ? _recent : _stars)
        .where((p) => p.toLowerCase().contains(query))
        .toList();
    return ListView(
      padding: EdgeInsets.all(pad),
      children: [
        if (recent) ...[
          const Text(
            'Create',
            style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _newFile(DocKind.word, 'Document', 'DOCX', width),
              _newFile(DocKind.sheet, 'Spreadsheet', 'XLSX', width),
              _newFile(DocKind.slides, 'Presentation', 'PPTX', width),
              _newFile(DocKind.text, 'Text file', 'TXT', width),
            ],
          ),
          const SizedBox(height: 36),
        ],
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              recent ? 'Recent files' : 'Starred files',
              style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
            ),
            SizedBox(
              width: available.clamp(0, 315).toDouble(),
              child: TextField(
                focusNode: _searchFocus,
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Search files',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(_search.clear),
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Material(
          color: colors.cardBackground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: colors.divider),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              if (paths.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 40,
                    horizontal: 16,
                  ),
                  child: Column(
                    children: [
                      Icon(
                        query.isNotEmpty
                            ? Icons.search_off
                            : recent
                            ? Icons.folder_open
                            : Icons.star_outline,
                        size: 38,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        query.isNotEmpty
                            ? 'No matching files'
                            : recent
                            ? 'Open a file to see it here.'
                            : 'Star a recent file to keep it here.',
                        textAlign: TextAlign.center,
                      ),
                      if (query.isEmpty && recent)
                        TextButton.icon(
                          onPressed: () => _run(_templates),
                          icon: const Icon(Icons.dashboard_outlined),
                          label: const Text('Browse templates'),
                        ),
                    ],
                  ),
                ),
              for (final path in paths)
                ListTile(
                  key: ValueKey(path),
                  leading: Icon(
                    DocKind.ofPath(path).icon,
                    color: DocKind.ofPath(path).color,
                  ),
                  title: Text(
                    documentDisplayName(path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: _stars.contains(path) ? 'Unstar' : 'Star',
                    icon: Icon(
                      _stars.contains(path) ? Icons.star : Icons.star_border,
                    ),
                    onPressed: () async {
                      await RecentFilesService.toggleStar(path);
                      await _refresh();
                    },
                  ),
                  onTap: () => _enqueue([path]),
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    final wide = MediaQuery.sizeOf(context).width >= 850;
    return CallbackShortcuts(
      bindings: {
        desktopKey(LogicalKeyboardKey.keyO): () => _run(_pick),
        desktopKey(LogicalKeyboardKey.keyN): () => _run(_templates),
        desktopKey(LogicalKeyboardKey.keyF): () => _searchFocus.requestFocus(),
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: Scaffold(
          key: _scaffold,
          backgroundColor: AppColors.of(context).background,
          appBar: wide
              ? null
              : AppBar(
                  title: const Text('DocHelper'),
                  actions: [
                    IconButton(
                      tooltip: 'Open file',
                      onPressed: () => _run(_pick),
                      icon: const Icon(Icons.folder_open),
                    ),
                  ],
                ),
          drawer: wide ? null : Drawer(child: _sidebar(true, theme)),
          body: Row(
            children: [
              if (wide) SizedBox(width: 228, child: _sidebar(false, theme)),
              Expanded(
                child: _section == _Section.tools
                    ? const ToolsScreen()
                    : Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1160),
                          child: LayoutBuilder(
                            builder: (_, constraints) =>
                                _files(constraints.maxWidth),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
