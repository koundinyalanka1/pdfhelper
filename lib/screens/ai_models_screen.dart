import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;

import '../ai/ai_model.dart';
import '../ai/ai_model_catalog.dart';
import '../ai/ai_service.dart';
import '../ai/litert_ai_model.dart';
import '../ai/model_store.dart';
import '../providers/theme_provider.dart';
import '../utils/format_utils.dart';

/// Manage on-device AI models:
/// - Download DocHelper's fine-tuned Gemma 4 E2B `.litertlm` from Firebase
///   Storage (manifest or direct URL) once published
/// - Import a locally exported `.litertlm` file (with chunked progress &
///   container validation)
/// - Download a `.litertlm` directly from a custom HTTPS/LAN URL
/// - Optional fallback download of stock Gemma 4 E2B from Hugging Face.
class AiModelsScreen extends StatefulWidget {
  const AiModelsScreen({super.key});

  @override
  State<AiModelsScreen> createState() => _AiModelsScreenState();
}

enum _DownloadTarget { none, docHelper, customUrl, baseGemma }

class _AiModelsScreenState extends State<AiModelsScreen> {
  static const Color _accent = Color(0xFF7C4DFF);

  List<AiModelDescriptor> _models = const [];
  String _activeId = '';
  bool _isLoading = true;
  bool _isImporting = false;
  int _importProgress = 0;

  _DownloadTarget _downloadTarget = _DownloadTarget.none;
  int _downloadProgress = 0;
  String _downloadStage = '';
  CancelToken? _cancelToken;

  DocHelperModelRelease _docHelperRelease = DocHelperAiCatalog.defaultRelease;

  AppColors _colors = AppColors(false);

  bool get _isDownloading => _downloadTarget != _DownloadTarget.none;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cancelToken?.cancel('Screen closed');
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await LiteRtGemmaRuntime.initialize();
      final models = await AiModelStore.instance.list();
      final active = await AiModelStore.instance.activeModelId();
      DocHelperModelRelease release = DocHelperAiCatalog.defaultRelease;
      if (DocHelperAiCatalog.isValidDownloadUrl(DocHelperAiCatalog.manifestUrl) &&
          !LiteRtGemmaRuntime.isUsingTestOverride) {
        try {
          release = await DocHelperAiCatalog.resolveRelease();
        } catch (_) {
          // Offline or unreachable manifest — keep static metadata cleanly.
        }
      }
      if (!mounted) return;
      setState(() {
        _models = models;
        _activeId = active;
        _docHelperRelease = release;
      });
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  AiModelDescriptor? get _installedDocHelperModel {
    for (final m in _models) {
      if (m.id == DocHelperAiCatalog.customModelId ||
          m.sourceLabel == 'DocHelper Fine-tuned') {
        return m;
      }
    }
    return null;
  }

  bool get _hasBaseGemma4 =>
      _models.any((m) => m.id == LiteRtGemmaRuntime.gemma4E2bModelId);

  bool get _hasDocHelperUpdate {
    final installed = _installedDocHelperModel;
    if (installed == null || !_docHelperRelease.hasDownloadUrl) return false;
    final installedVer = installed.version;
    return installedVer != null &&
        installedVer.isNotEmpty &&
        installedVer != _docHelperRelease.version;
  }

  Future<void> _downloadDocHelper() async {
    if (_isDownloading) return;
    final cancel = CancelToken();
    setState(() {
      _downloadTarget = _DownloadTarget.docHelper;
      _downloadProgress = 0;
      _downloadStage = 'Preparing download…';
      _cancelToken = cancel;
    });
    try {
      final release =
          DocHelperAiCatalog.isValidDownloadUrl(DocHelperAiCatalog.manifestUrl)
              ? await DocHelperAiCatalog.resolveRelease()
              : _docHelperRelease;
      await AiModelStore.instance.downloadDocHelperModel(
        release,
        cancelToken: cancel,
        onStage: (stage) {
          if (mounted) setState(() => _downloadStage = stage);
        },
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
      );
      await _load();
      if (mounted) _snack('${release.name} downloaded and activated');
    } on AiException catch (e) {
      if (mounted) _snack(e.message);
    } catch (e) {
      if (mounted) _snack('Download failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _downloadTarget = _DownloadTarget.none;
          _downloadStage = '';
          _cancelToken = null;
        });
      }
    }
  }

  Future<void> _downloadBaseGemma4() async {
    if (_isDownloading) return;
    final cancel = CancelToken();
    setState(() {
      _downloadTarget = _DownloadTarget.baseGemma;
      _downloadProgress = 0;
      _downloadStage = 'Downloading base Gemma 4 E2B…';
      _cancelToken = cancel;
    });
    try {
      await AiModelStore.instance.downloadGemma4E2b(
        cancelToken: cancel,
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
      );
      await _load();
      if (mounted) _snack('Base Gemma 4 E2B downloaded and activated');
    } on AiException catch (e) {
      if (mounted) _snack(e.message);
    } catch (e) {
      if (mounted) _snack('Download failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _downloadTarget = _DownloadTarget.none;
          _downloadStage = '';
          _cancelToken = null;
        });
      }
    }
  }

  Future<void> _promptDownloadFromUrl() async {
    if (_isDownloading || _isImporting) return;
    final result = await showDialog<({String url, String sha256})>(
      context: context,
      builder: (_) => const _DownloadUrlDialog(accent: _accent),
    );
    if (result == null || result.url.isEmpty) return;

    final cancel = CancelToken();
    setState(() {
      _downloadTarget = _DownloadTarget.customUrl;
      _downloadProgress = 0;
      _downloadStage = 'Downloading model from URL…';
      _cancelToken = cancel;
    });
    try {
      final descriptor = await AiModelStore.instance.downloadFromUrl(
        result.url,
        expectedSha256: result.sha256,
        cancelToken: cancel,
        onStage: (stage) {
          if (mounted) setState(() => _downloadStage = stage);
        },
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
      );
      await _load();
      if (mounted) _snack('${descriptor.name} downloaded and activated');
    } on AiException catch (e) {
      if (mounted) _snack(e.message);
    } catch (e) {
      if (mounted) _snack('Download failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _downloadTarget = _DownloadTarget.none;
          _downloadStage = '';
          _cancelToken = null;
        });
      }
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel('Cancelled by user');
  }

  Future<void> _import() async {
    if (_isImporting || _isDownloading) return;
    setState(() {
      _isImporting = true;
      _importProgress = 0;
    });
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: AiRuntime.values
            .expand((r) => r.extensions)
            .toList(),
      );
      final path = result?.path;
      if (path == null) return;
      final descriptor = await AiModelStore.instance.import(
        path,
        onProgress: (p) {
          if (mounted) setState(() => _importProgress = p);
        },
      );
      await AiModelStore.instance.setActiveModelId(descriptor.id);
      await _load();
      if (mounted) _snack('${descriptor.name} imported and activated');
    } on AiException catch (e) {
      if (mounted) _snack(e.message);
    } catch (e) {
      if (mounted) _snack('Could not import that model: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
          _importProgress = 0;
        });
      }
    }
  }

  Future<void> _select(AiModelDescriptor model) async {
    await AiModelStore.instance.setActiveModelId(model.id);
    await _load();
  }

  Future<void> _delete(AiModelDescriptor model) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final colors = AppColors.of(ctx);
        return AlertDialog(
          backgroundColor: colors.cardBackground,
          title: Text(
            'Delete model?',
            style: TextStyle(color: colors.textPrimary),
          ),
          content: Text(
            '${model.name} will be removed from this device and its storage '
            'space freed. You can download or import it again later.',
            style: TextStyle(color: colors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Cancel',
                style: TextStyle(color: colors.textSecondary),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    if (model.id == _activeId) {
      await AiService.instance.unloadActiveModel();
    }
    await AiModelStore.instance.delete(model);
    await _load();
  }

  void _snack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    _colors = AppColors.of(context);
    return Scaffold(
      backgroundColor: _colors.background,
      appBar: AppBar(
        backgroundColor: _colors.cardBackground,
        elevation: 0,
        iconTheme: IconThemeData(color: _colors.textPrimary),
        title: Text(
          'AI models',
          style: TextStyle(color: _colors.textPrimary, fontSize: 17),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: _accent))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                _buildExplainer(),
                const SizedBox(height: 16),
                if (_installedDocHelperModel == null || _hasDocHelperUpdate) ...[
                  _buildDocHelperModelCard(),
                  const SizedBox(height: 14),
                ],
                if (_downloadTarget == _DownloadTarget.customUrl) ...[
                  _buildActiveCustomDownloadCard(),
                  const SizedBox(height: 14),
                ],
                if (!_hasBaseGemma4) ...[
                  _buildBaseGemma4Card(),
                  const SizedBox(height: 16),
                ],
                ..._models.map(_buildModelTile),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: (_isImporting || _isDownloading) ? null : _import,
                  icon: _isImporting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(
                    _isImporting
                        ? (_importProgress > 0
                            ? 'Importing .litertlm… $_importProgress%'
                            : 'Validating .litertlm…')
                        : 'Import a custom .litertlm model',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _accent,
                    side: const BorderSide(color: _accent),
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed:
                      (_isImporting || _isDownloading)
                          ? null
                          : _promptDownloadFromUrl,
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: const Text('Download .litertlm from URL'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _colors.textPrimary,
                    side: BorderSide(color: _colors.divider),
                    minimumSize: const Size.fromHeight(46),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Accepted: '
                  '${AiRuntime.values.expand((r) => r.extensions).map((e) => ".$e").join(", ")}. '
                  'Models are stored in app-private storage and run locally on Android & iOS via LiteRT-LM.',
                  style: TextStyle(color: _colors.textTertiary, fontSize: 11.5),
                ),
              ],
            ),
    );
  }

  Widget _buildExplainer() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.lock_rounded, color: _accent, size: 18),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'DocHelper AI runs Gemma 4 E2B directly on your phone (Android & '
              'iOS) via Google LiteRT-LM. Document reading, summarizing, and '
              'creating/editing files use DocHelper\'s Rust engines completely '
              'offline; web search only runs when you switch it on.',
              style: TextStyle(color: _colors.textSecondary, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDocHelperModelCard() {
    final release = _docHelperRelease;
    final configured = release.hasDownloadUrl ||
        DocHelperAiCatalog.isFirebaseHostingConfigured;
    final downloading = _downloadTarget == _DownloadTarget.docHelper;
    final sizeLabel = release.sizeBytes > 0
        ? formatFileSize(release.sizeBytes)
        : '~2.5 GB';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _colors.cardBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _accent.withValues(alpha: 0.6), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome_rounded, color: _accent, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _hasDocHelperUpdate
                      ? 'DocHelper Gemma 4 E2B (Update v${release.version})'
                      : 'DocHelper Gemma 4 E2B (Recommended)',
                  style: TextStyle(
                    color: _colors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Fine-tuned for DocHelper\'s 11 Rust & web tools · Multilingual '
            '(EN, Telugu, Hindi + 10 more) · $sizeLabel · ${release.quantization}',
            style: TextStyle(color: _colors.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          if (downloading)
            _buildDownloadProgressBar(
              label: _downloadStage.isNotEmpty
                  ? _downloadStage
                  : 'Downloading DocHelper AI…',
            )
          else if (configured)
            FilledButton.icon(
              onPressed: _isDownloading ? null : _downloadDocHelper,
              icon: const Icon(Icons.cloud_download_rounded, size: 18),
              label: Text(
                _hasDocHelperUpdate
                    ? 'Update DocHelper Gemma 4 E2B'
                    : 'Download DocHelper Gemma 4 E2B',
              ),
              style: FilledButton.styleFrom(
                backgroundColor: _accent,
                minimumSize: const Size.fromHeight(44),
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Firebase Storage download URL is not connected yet. '
                  'Import your exported dochelper-gemma4-e2b-v1.litertlm '
                  'file or paste a Firebase Storage URL below.',
                  style: TextStyle(color: _colors.textTertiary, fontSize: 12),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: (_isImporting || _isDownloading) ? null : _import,
                  icon: const Icon(Icons.upload_file_rounded, size: 18),
                  label: const Text('Import DocHelper .litertlm'),
                  style: FilledButton.styleFrom(
                    backgroundColor: _accent,
                    minimumSize: const Size.fromHeight(44),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildActiveCustomDownloadCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _colors.cardBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _accent.withValues(alpha: 0.4)),
      ),
      child: _buildDownloadProgressBar(
        label: _downloadStage.isNotEmpty
            ? _downloadStage
            : 'Downloading custom .litertlm…',
      ),
    );
  }

  Widget _buildBaseGemma4Card() {
    final gemma = LiteRtGemmaRuntime.gemma4E2bDescriptor;
    final downloading = _downloadTarget == _DownloadTarget.baseGemma;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _colors.cardBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _colors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.memory_rounded, color: _colors.textSecondary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Gemma 4 E2B (Base · Hugging Face)',
                  style: TextStyle(
                    color: _colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Stock Apache 2.0 Gemma 4 E2B · ${formatFileSize(gemma.sizeBytes)} · '
            'General fallback without DocHelper fine-tuning',
            style: TextStyle(color: _colors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 10),
          if (downloading)
            _buildDownloadProgressBar(
              label: 'Downloading Base Gemma 4 E2B…',
            )
          else
            OutlinedButton.icon(
              onPressed: _isDownloading ? null : _downloadBaseGemma4,
              icon: const Icon(Icons.download_rounded, size: 17),
              label: const Text('Download Base Gemma 4 E2B'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _accent,
                side: BorderSide(color: _accent.withValues(alpha: 0.6)),
                minimumSize: const Size.fromHeight(40),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDownloadProgressBar({required String label}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(
          value: _downloadProgress > 0 ? _downloadProgress / 100 : null,
          color: _accent,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                '$label $_downloadProgress%',
                style: TextStyle(color: _colors.textSecondary, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: _cancelDownload,
              child: Text(
                'Cancel',
                style: TextStyle(color: Colors.red.shade400, fontSize: 12.5),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildModelTile(AiModelDescriptor model) {
    final isActive = model.id == _activeId;
    final runnable = model.isBuiltIn || AiRuntimeRegistry.supports(model.runtime);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: _colors.cardBackground,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: isActive ? _accent : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: ListTile(
          onTap: () => _select(model),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 4,
          ),
          leading: Icon(
            model.isBuiltIn ? Icons.bolt_rounded : Icons.memory_rounded,
            color: isActive ? _accent : _colors.textTertiary,
          ),
          title: Text(
            model.name,
            style: TextStyle(
              color: _colors.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              [
                if (model.sourceLabel != null && model.sourceLabel!.isNotEmpty)
                  model.sourceLabel!
                else
                  model.runtime.label,
                if (model.version != null && model.version!.isNotEmpty)
                  'v${model.version}',
                if (model.sizeBytes > 0) formatFileSize(model.sizeBytes),
                if (model.quantization.isNotEmpty) model.quantization,
                if (!runnable) 'runtime not installed',
              ].join(' · '),
              style: TextStyle(
                color: runnable ? _colors.textTertiary : Colors.orange,
                fontSize: 11.5,
              ),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive)
                const Icon(
                  Icons.check_circle_rounded,
                  color: _accent,
                  size: 20,
                ),
              if (!model.isBuiltIn)
                IconButton(
                  tooltip: 'Delete',
                  onPressed: () => _delete(model),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.red.shade400,
                    size: 20,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadUrlDialog extends StatefulWidget {
  const _DownloadUrlDialog({required this.accent});

  final Color accent;

  @override
  State<_DownloadUrlDialog> createState() => _DownloadUrlDialogState();
}

class _DownloadUrlDialogState extends State<_DownloadUrlDialog> {
  final _urlController = TextEditingController();
  final _shaController = TextEditingController();

  @override
  void dispose() {
    _urlController.dispose();
    _shaController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return AlertDialog(
      backgroundColor: colors.cardBackground,
      title: Text(
        'Download .litertlm from URL',
        style: TextStyle(color: colors.textPrimary, fontSize: 16),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Paste a Firebase Storage download link or a direct HTTPS '
              'link to your exported .litertlm model.',
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlController,
              autofocus: true,
              keyboardType: TextInputType.url,
              style: TextStyle(color: colors.textPrimary, fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Model URL',
                hintText: 'https://firebasestorage.googleapis.com/...',
                border: const OutlineInputBorder(),
                labelStyle: TextStyle(color: colors.textSecondary),
                hintStyle: TextStyle(color: colors.textTertiary),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _shaController,
              style: TextStyle(color: colors.textPrimary, fontSize: 12.5),
              decoration: InputDecoration(
                labelText: 'SHA-256 checksum (optional)',
                hintText: '64-character hex digest',
                border: const OutlineInputBorder(),
                labelStyle: TextStyle(color: colors.textSecondary),
                hintStyle: TextStyle(color: colors.textTertiary),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel', style: TextStyle(color: colors.textSecondary)),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(context, (
              url: _urlController.text.trim(),
              sha256: _shaController.text.trim(),
            ));
          },
          style: FilledButton.styleFrom(backgroundColor: widget.accent),
          child: const Text('Download'),
        ),
      ],
    );
  }
}
