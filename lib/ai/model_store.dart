import 'dart:convert';
import 'dart:io';

import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/error_logger.dart';
import 'ai_model.dart';
import 'ai_model_catalog.dart';
import 'extractive_model.dart';
import 'litert_ai_model.dart';

/// Where on-device model weights live, and which one is active.
///
/// Supports:
/// - The built-in zero-download [ExtractiveModel]
/// - DocHelper's custom fine-tuned Gemma 4 E2B downloaded from Firebase
///   Storage (or any HTTPS URL) and managed by `flutter_edge_ai`
/// - Stock Gemma 4 E2B installed via LiteRT-LM's Hugging Face catalog
/// - Locally imported `.litertlm` / `.gguf` / `.task` / `.onnx` files stored in
///   `<app support>/ai_models/`.
class AiModelStore {
  AiModelStore._();
  static final AiModelStore instance = AiModelStore._();

  static const String _activeModelKey = 'ai.activeModelId';
  static const String _gemma4InstalledKey = 'ai.gemma4E2bInstalled';
  static const String _managedModelsKey = 'ai.managedLiteRtModels';
  static const String _modelDirName = 'ai_models';

  Future<Directory> _modelsDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/$_modelDirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Every model installed on this device: the built-in extractive model,
  /// DocHelper's downloaded custom models, stock Gemma 4 E2B (if downloaded),
  /// plus any locally imported weights.
  Future<List<AiModelDescriptor>> list() async {
    final models = <AiModelDescriptor>[ExtractiveModel.builtInDescriptor];

    try {
      final managed = await _loadManagedDescriptors();
      for (final m in managed) {
        final filename = m.installFilename;
        if (filename == null || filename.isEmpty) continue;
        // Keep the entry if either tests bypassed the native plugin or
        // flutter_edge_ai confirms it is installed.
        final present =
            LiteRtGemmaRuntime.isUsingTestOverride ||
            await LiteRtGemmaRuntime.isManagedModelInstalled(filename);
        if (present && models.every((x) => x.id != m.id)) {
          models.add(m);
        }
      }
    } catch (e) {
      logError('AiModelStore.list.managed', e);
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final markedInstalled = prefs.getBool(_gemma4InstalledKey) ?? false;
      final catalogInstalled =
          markedInstalled || await LiteRtGemmaRuntime.isGemma4E2bInstalled();
      if (catalogInstalled &&
          models.every((m) => m.id != LiteRtGemmaRuntime.gemma4E2bModelId)) {
        models.add(LiteRtGemmaRuntime.gemma4E2bDescriptor);
      }
    } catch (e) {
      logError('AiModelStore.list.catalog', e);
    }

    try {
      final dir = await _modelsDir();
      for (final entity in await dir.list().toList()) {
        if (entity is! File) continue;
        // Ignore temporary partial copies left by interrupted imports.
        if (entity.path.endsWith('.part')) continue;
        final descriptor = await _describe(entity);
        if (descriptor != null &&
            models.every((m) => m.id != descriptor.id)) {
          models.add(descriptor);
        }
      }
    } catch (e) {
      logError('AiModelStore.list', e);
    }
    return models;
  }

  /// Download and activate DocHelper's fine-tuned Gemma 4 E2B `.litertlm`
  /// bundle from Firebase Storage (direct URL or manifest release).
  Future<AiModelDescriptor> downloadDocHelperModel(
    DocHelperModelRelease release, {
    void Function(int percent)? onProgress,
    void Function(String stage)? onStage,
    CancelToken? cancelToken,
  }) async {
    final descriptor = await LiteRtGemmaRuntime.downloadDocHelperModel(
      release,
      onProgress: onProgress,
      onStage: onStage,
      cancelToken: cancelToken,
    );
    await _upsertManagedDescriptor(descriptor);
    await setActiveModelId(descriptor.id);
    return descriptor;
  }

  /// Download and activate a `.litertlm` model from a user-supplied URL
  /// (e.g. a Firebase Storage link or local LAN test server).
  Future<AiModelDescriptor> downloadFromUrl(
    String url, {
    String? displayName,
    String? expectedSha256,
    void Function(int percent)? onProgress,
    void Function(String stage)? onStage,
    CancelToken? cancelToken,
    bool allowInsecureLocal = true,
  }) async {
    final filename = DocHelperAiCatalog.filenameFromUrl(url);
    final check = await LiteRtGemmaRuntime.downloadFromUrl(
      url: url,
      filename: filename,
      expectedSha256: expectedSha256,
      onProgress: onProgress,
      onStage: onStage,
      cancelToken: cancelToken,
      allowInsecureLocal: allowInsecureLocal,
    );
    final stem = filename.endsWith('.litertlm')
        ? filename.substring(0, filename.length - '.litertlm'.length)
        : filename;
    final id = filename == DocHelperAiCatalog.defaultFilename
        ? DocHelperAiCatalog.customModelId
        : 'litertlm.$stem'.toLowerCase();
    final descriptor = AiModelDescriptor(
      id: id,
      name: (displayName ?? '').trim().isNotEmpty
          ? displayName!.trim()
          : (id == DocHelperAiCatalog.customModelId
              ? 'DocHelper Gemma 4 E2B'
              : stem),
      runtime: AiRuntime.liteRtLm,
      installFilename: filename,
      sizeBytes: check.fileLength,
      contextTokens: 4096,
      quantization: _quantizationFromName(stem).isNotEmpty
          ? _quantizationFromName(stem)
          : 'INT4 QAT',
      requiresDownload: true,
      sourceLabel: url.contains('firebasestorage')
          ? 'Firebase Storage'
          : 'Custom URL',
    );
    await _upsertManagedDescriptor(descriptor);
    await setActiveModelId(descriptor.id);
    return descriptor;
  }

  /// Download and activate the stock Gemma 4 E2B `.litertlm` bundle from
  /// Hugging Face via LiteRT-LM's built-in catalog.
  Future<AiModelDescriptor> downloadGemma4E2b({
    void Function(int percent)? onProgress,
    String? huggingFaceToken,
    CancelToken? cancelToken,
  }) async {
    final descriptor = await LiteRtGemmaRuntime.downloadGemma4E2b(
      onProgress: onProgress,
      huggingFaceToken: huggingFaceToken,
      cancelToken: cancelToken,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_gemma4InstalledKey, true);
    await setActiveModelId(descriptor.id);
    return descriptor;
  }

  /// Validate and copy [sourcePath] into the app's private model directory
  /// using chunked async streaming + atomic `.part` rename so multi-GB imports
  /// never freeze the UI or leave half-written files behind.
  Future<AiModelDescriptor> import(
    String sourcePath, {
    void Function(int percent)? onProgress,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw AiException('That model file no longer exists.');
    }
    final runtime = runtimeForFile(sourcePath);
    if (runtime == null) {
      throw AiException(
        'Unsupported model format. Expected one of: '
        '${AiRuntime.values.expand((r) => r.extensions).join(", ")}.',
      );
    }
    if (runtime == AiRuntime.liteRtLm) {
      await LiteRtGemmaRuntime.validateBundleFile(sourcePath);
    }

    final dir = await _modelsDir();
    final name = sourcePath.split(RegExp(r'[/\\]')).last;
    final dest = File('${dir.path}/$name');

    if (File(sourcePath).absolute.path != dest.absolute.path) {
      final part = File('${dest.path}.part');
      final totalBytes = await source.length();
      var copied = 0;
      var lastReported = -1;
      final sink = part.openWrite();
      try {
        await for (final chunk in source.openRead()) {
          sink.add(chunk);
          copied += chunk.length;
          if (onProgress != null && totalBytes > 0) {
            final pct = ((copied * 99) ~/ totalBytes).clamp(0, 99);
            if (pct != lastReported) {
              lastReported = pct;
              onProgress(pct);
            }
          }
        }
        await sink.flush();
        await sink.close();
        if (await dest.exists()) {
          await dest.delete();
        }
        await part.rename(dest.path);
      } catch (e) {
        try {
          await sink.close();
        } catch (_) {}
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
        rethrow;
      }
    }

    onProgress?.call(100);
    final descriptor = await _describe(dest);
    if (descriptor == null) {
      throw AiException('Could not read the imported model.');
    }
    return descriptor;
  }

  /// Remove [descriptor] from disk and from `flutter_edge_ai`'s managed
  /// storage so deleting a model actually frees its gigabytes.
  Future<void> delete(AiModelDescriptor descriptor) async {
    if (descriptor.id == LiteRtGemmaRuntime.gemma4E2bModelId) {
      await LiteRtGemmaRuntime.uninstallManagedModel(
        LiteRtGemmaRuntime.gemma4E2bInstallFilename,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_gemma4InstalledKey, false);
    } else if (descriptor.installFilename != null &&
        descriptor.installFilename!.isNotEmpty) {
      await LiteRtGemmaRuntime.uninstallManagedModel(
        descriptor.installFilename!,
      );
      await _removeManagedDescriptor(descriptor.id);
    }

    final path = descriptor.filePath;
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (e) {
        logError('AiModelStore.delete', e);
      }
    }
    if (await activeModelId() == descriptor.id) {
      await setActiveModelId(ExtractiveModel.builtInDescriptor.id);
    }
  }

  Future<String> activeModelId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_activeModelKey) ??
        ExtractiveModel.builtInDescriptor.id;
  }

  Future<void> setActiveModelId(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeModelKey, id);
  }

  /// Instantiate the active model, falling back to [ExtractiveModel] whenever
  /// the stored choice is gone or its runtime has no factory registered.
  Future<LocalAiModel> loadActiveModel() async {
    final id = await activeModelId();
    if (id == ExtractiveModel.builtInDescriptor.id) return ExtractiveModel();

    final descriptor = (await list()).where((m) => m.id == id).firstOrNull;
    if (descriptor == null) return ExtractiveModel();

    final model = AiRuntimeRegistry.create(descriptor);
    if (model == null) {
      logError(
        'AiModelStore',
        'no runtime registered for ${descriptor.runtime.label}; '
            'falling back to the built-in model',
      );
      return ExtractiveModel();
    }
    return model;
  }

  /// Which runtime, if any, can execute the file at [path].
  static AiRuntime? runtimeForFile(String path) {
    final ext = path.split('.').last.toLowerCase();
    for (final runtime in AiRuntime.values) {
      if (runtime.extensions.contains(ext)) return runtime;
    }
    return null;
  }

  Future<List<AiModelDescriptor>> _loadManagedDescriptors() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_managedModelsKey);
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    final out = <AiModelDescriptor>[];
    for (final item in decoded.whereType<Map>()) {
      final id = item['id'] as String? ?? '';
      final name = item['name'] as String? ?? '';
      final installFilename = item['installFilename'] as String? ?? '';
      if (id.isEmpty || name.isEmpty || installFilename.isEmpty) continue;
      out.add(
        AiModelDescriptor(
          id: id,
          name: name,
          runtime: AiRuntime.liteRtLm,
          installFilename: installFilename,
          sizeBytes: (item['sizeBytes'] as num?)?.toInt() ?? 0,
          contextTokens: (item['contextTokens'] as num?)?.toInt() ?? 4096,
          quantization: item['quantization'] as String? ?? '',
          requiresDownload: true,
          version: item['version'] as String?,
          sourceLabel: item['sourceLabel'] as String?,
        ),
      );
    }
    return out;
  }

  Future<void> _saveManagedDescriptors(List<AiModelDescriptor> items) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode([
      for (final m in items)
        {
          'id': m.id,
          'name': m.name,
          'installFilename': m.installFilename,
          'sizeBytes': m.sizeBytes,
          'contextTokens': m.contextTokens,
          'quantization': m.quantization,
          if (m.version != null) 'version': m.version,
          if (m.sourceLabel != null) 'sourceLabel': m.sourceLabel,
        },
    ]);
    await prefs.setString(_managedModelsKey, encoded);
  }

  Future<void> _upsertManagedDescriptor(AiModelDescriptor descriptor) async {
    final current = (await _loadManagedDescriptors())
        .where((m) => m.id != descriptor.id)
        .toList();
    current.insert(0, descriptor);
    await _saveManagedDescriptors(current);
  }

  Future<void> _removeManagedDescriptor(String id) async {
    final current = (await _loadManagedDescriptors())
        .where((m) => m.id != id)
        .toList();
    await _saveManagedDescriptors(current);
  }

  Future<AiModelDescriptor?> _describe(File file) async {
    final runtime = runtimeForFile(file.path);
    if (runtime == null) return null;
    final name = file.path.split(RegExp(r'[/\\]')).last;
    final stem = name.contains('.')
        ? name.substring(0, name.lastIndexOf('.'))
        : name;
    final isDocHelperBundle =
        stem.toLowerCase().contains('dochelper') &&
        runtime == AiRuntime.liteRtLm;
    return AiModelDescriptor(
      id: '${runtime.name}.$stem'.toLowerCase(),
      name: isDocHelperBundle ? 'DocHelper Gemma 4 E2B ($stem)' : stem,
      runtime: runtime,
      filePath: file.path,
      sizeBytes: await file.length(),
      contextTokens: runtime == AiRuntime.liteRtLm ? 4096 : 2048,
      quantization: _quantizationFromName(stem),
      sourceLabel: isDocHelperBundle ? 'DocHelper Fine-tuned' : 'Imported',
    );
  }

  static String _quantizationFromName(String stem) {
    final match = RegExp(
      r'(?:^|[-_.])(q\d+(?:_[a-z0-9]+)*|f16|f32|bf16)(?:$|[-_.])',
      caseSensitive: false,
    ).firstMatch(stem);
    return match?.group(1)?.toUpperCase() ?? '';
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
