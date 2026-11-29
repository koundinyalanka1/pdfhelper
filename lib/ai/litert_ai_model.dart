import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

import '../utils/error_logger.dart';
import 'ai_model.dart';
import 'ai_model_catalog.dart';
import 'sha256_file.dart';

/// Metadata parsed from a `.litertlm` bundle header without loading weights.
class LiteRtBundleCheck {
  const LiteRtBundleCheck({
    required this.fileLength,
    required this.hasVisionEncoder,
    required this.hasMtpDrafter,
    required this.isCompiledForNpu,
    this.npuTargetLabel,
  });

  final int fileLength;
  final bool hasVisionEncoder;
  final bool hasMtpDrafter;
  final bool isCompiledForNpu;
  final String? npuTargetLabel;
}

/// Manages the cross-platform (Android, iOS, macOS, Windows, Linux) Google
/// LiteRT-LM runtime for Gemma 4 E2B via `flutter_edge_ai` +
/// `flutter_edge_ai_litertlm`.
class LiteRtGemmaRuntime {
  LiteRtGemmaRuntime._();

  /// Official base Gemma 4 E2B model ID in `LiteRtLmModels`.
  static const String gemma4E2bCatalogId = 'gemma-4-e2b-it';

  /// Stable descriptor ID stored in [AiModelStore] for the stock HF bundle.
  static const String gemma4E2bModelId = 'litertlm.gemma-4-e2b-it';

  static String get gemma4E2bInstallFilename =>
      LiteRtLmModels.gemma4E2bIt.generic.file.installFilename;

  static AiModelDescriptor get gemma4E2bDescriptor => AiModelDescriptor(
    id: gemma4E2bModelId,
    name: 'Gemma 4 E2B (Base)',
    runtime: AiRuntime.liteRtLm,
    installFilename: gemma4E2bInstallFilename,
    sizeBytes: LiteRtLmModels.gemma4E2bIt.generic.file.sizeBytes,
    contextTokens: 4096,
    quantization: 'Mixed 2/4/8-bit',
    requiresDownload: true,
    catalogId: gemma4E2bCatalogId,
    sourceLabel: 'Hugging Face',
  );

  /// Lets widget tests bypass native plugin platform channels cleanly.
  @visibleForTesting
  static bool? availableOverride;

  /// Lets unit tests skip header validation when testing storage mechanics with
  /// synthetic files. Production builds always validate `.litertlm` headers.
  @visibleForTesting
  static bool skipBundleValidationForTesting = false;

  static Future<void>? _initFuture;
  static bool _available = false;

  static bool get isAvailable => availableOverride ?? _available;

  /// True when a test has explicitly overridden runtime availability.
  static bool get isUsingTestOverride => availableOverride != null;

  /// Initialize `FlutterEdgeAi` with `LiteRtLmEngine` and register
  /// [AiRuntime.liteRtLm] in [AiRuntimeRegistry]. Safe to call multiple times
  /// and never throws (e.g. inside headless widget tests).
  static Future<void> initialize() {
    AiRuntimeRegistry.register(
      AiRuntime.liteRtLm,
      (descriptor) => LiteRtGemmaModel(descriptor),
    );
    if (availableOverride != null) return Future<void>.value();
    return _initFuture ??= _doInitialize();
  }

  static Future<void> _doInitialize() async {
    try {
      await FlutterEdgeAi.initialize(
        inferenceEngines: const [LiteRtLmEngine()],
      );
      _available = true;
    } catch (e, stack) {
      _available = false;
      logError('LiteRtGemmaRuntime.initialize', e, stack);
    }
  }

  /// Inspect a `.litertlm` container header natively without loading weights
  /// into memory. Throws [AiException] if the file is missing, truncated, or
  /// not a valid `.litertlm` bundle.
  static Future<LiteRtBundleCheck> validateBundleFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw AiException('Model file not found at $filePath.');
    }
    final fileSize = await file.length();
    if (skipBundleValidationForTesting) {
      return LiteRtBundleCheck(
        fileLength: fileSize,
        hasVisionEncoder: false,
        hasMtpDrafter: false,
        isCompiledForNpu: false,
      );
    }
    try {
      final info = await readLiteRtLmBundleInfo(filePath);
      if (!info.isComplete) {
        throw AiException(
          'This .litertlm model file appears incomplete or truncated '
          '(${info.fileLength} of ${info.expectedLength} bytes). '
          'Please download or export it again.',
        );
      }
      if (info.textModel == null) {
        throw AiException(
          'This .litertlm bundle does not contain a text language model.',
        );
      }
      return LiteRtBundleCheck(
        fileLength: info.fileLength,
        hasVisionEncoder: info.visionEncoder != null,
        hasMtpDrafter: info.hasMtpDrafter,
        isCompiledForNpu: info.isCompiledForNpu,
        npuTargetLabel: info.npuTarget?.toString(),
      );
    } on AiException {
      rethrow;
    } on LiteRtLmBundleException catch (e) {
      throw AiException(
        'Not a valid .litertlm model file (${e.problem.name}). '
        'Make sure the file finished exporting cleanly.',
      );
    } catch (e) {
      throw AiException('Could not read .litertlm model header: $e');
    }
  }

  /// Download and install DocHelper's fine-tuned Gemma 4 E2B `.litertlm`
  /// bundle from Firebase Storage (or any HTTPS URL), with progress tracking,
  /// cancellation, container header check, and optional SHA-256 verification.
  static Future<AiModelDescriptor> downloadDocHelperModel(
    DocHelperModelRelease release, {
    void Function(int percent)? onProgress,
    void Function(String stage)? onStage,
    CancelToken? cancelToken,
  }) async {
    if (!release.hasDownloadUrl) {
      throw AiException(
        'DocHelper AI cloud download URL is not configured yet. '
        'Import a local .litertlm file or enter a Firebase Storage URL instead.',
      );
    }
    final check = await downloadFromUrl(
      url: release.downloadUrl,
      filename: release.filename,
      expectedSizeBytes: release.sizeBytes > 0 ? release.sizeBytes : null,
      expectedSha256: release.sha256,
      onProgress: onProgress,
      onStage: onStage,
      cancelToken: cancelToken,
    );
    return release.toDescriptor(actualSizeBytes: check.fileLength);
  }

  /// Download and install any Gemma 4 `.litertlm` bundle from an HTTPS/HTTP URL
  /// (such as a Firebase Storage download link), validating the container and
  /// optional SHA-256 checksum before activating it.
  static Future<LiteRtBundleCheck> downloadFromUrl({
    required String url,
    required String filename,
    int? expectedSizeBytes,
    String? expectedSha256,
    void Function(int percent)? onProgress,
    void Function(String stage)? onStage,
    CancelToken? cancelToken,
    bool allowInsecureLocal = false,
  }) async {
    if (!DocHelperAiCatalog.isValidDownloadUrl(
      url,
      allowInsecureLocal: allowInsecureLocal,
    )) {
      throw AiException('Enter a valid HTTPS model download URL.');
    }
    await initialize();
    if (!_available) {
      throw AiException(
        'The LiteRT-LM runtime is not initialized on this platform.',
      );
    }

    onStage?.call('Downloading model…');
    final builder = FlutterEdgeAi.installModel(
      modelType: ModelType.gemma4,
      fileType: ModelFileType.litertlm,
    ).fromNetwork(
      url.trim(),
      filename: filename,
      expectedSize:
          expectedSizeBytes != null && expectedSizeBytes > 0
              ? expectedSizeBytes
              : null,
    );
    if (onProgress != null) {
      builder.withProgress((p) => onProgress(p.clamp(0, 99)));
    }
    if (cancelToken != null) {
      builder.withCancelToken(cancelToken);
    }

    try {
      await builder.install();
    } on DownloadCancelledException {
      throw AiException('Download cancelled.');
    }

    final installedPath = await FlutterEdgeAi.getModelPath(filename);
    try {
      onStage?.call('Verifying model bundle…');
      final check = await validateBundleFile(installedPath);
      final expectedHash = (expectedSha256 ?? '').trim().toLowerCase();
      if (expectedHash.isNotEmpty) {
        onStage?.call('Verifying SHA-256 checksum…');
        final actualHash = await Sha256Digest.hashFile(installedPath);
        if (actualHash != expectedHash) {
          throw AiException(
            'Downloaded model failed integrity check (SHA-256 mismatch). '
            'The corrupted download was removed; please try again.',
          );
        }
      }
      onProgress?.call(100);
      return check;
    } catch (_) {
      // Remove any corrupt or mismatched file immediately so gigabytes are not
      // left stranded on disk.
      await uninstallManagedModel(filename);
      rethrow;
    }
  }

  /// Download and install the stock Apache-2.0 Gemma 4 E2B `.litertlm`
  /// bundle (~2.59 GB, ungated) from Hugging Face via LiteRT-LM's catalog.
  static Future<AiModelDescriptor> downloadGemma4E2b({
    void Function(int percent)? onProgress,
    String? huggingFaceToken,
    CancelToken? cancelToken,
  }) async {
    await initialize();
    if (!_available) {
      throw AiException(
        'The LiteRT-LM runtime is not initialized on this platform.',
      );
    }
    final variant = LiteRtLmModels.gemma4E2bIt.generic;
    final builder = FlutterEdgeAi.installModelFromCatalog(
      variant,
      token: huggingFaceToken,
    );
    if (onProgress != null) {
      builder.withProgress((p) => onProgress(p.clamp(0, 100)));
    }
    if (cancelToken != null) {
      builder.withCancelToken(cancelToken);
    }
    try {
      await builder.install();
    } on DownloadCancelledException {
      throw AiException('Download cancelled.');
    }
    return gemma4E2bDescriptor;
  }

  /// Whether a runtime-managed model filename is installed in `flutter_edge_ai`.
  static Future<bool> isManagedModelInstalled(String filename) async {
    await initialize();
    if (availableOverride != null || !_available) return false;
    try {
      return await FlutterEdgeAi.isModelInstalled(filename)
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
    } catch (_) {
      return false;
    }
  }

  /// Whether the stock Gemma 4 E2B catalog file is already installed.
  static Future<bool> isGemma4E2bInstalled() =>
      isManagedModelInstalled(gemma4E2bInstallFilename);

  /// Uninstall a managed model from `flutter_edge_ai`, closing any active
  /// native handle and deleting its multi-GB file from storage.
  static Future<void> uninstallManagedModel(String filename) async {
    if (availableOverride != null || !_available) return;
    try {
      final installed = await FlutterEdgeAi.isModelInstalled(filename)
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      if (!installed) return;
      await FlutterEdgeAi.uninstallModel(filename);
    } catch (e, stack) {
      logError('LiteRtGemmaRuntime.uninstallManagedModel', e, stack);
    }
  }
}

/// On-device Gemma 4 E2B model backed by Google LiteRT-LM (`.litertlm`).
///
/// Works on Android, iOS, and desktop (GPU on mobile with automatic CPU
/// fallback). Speculative decoding is explicitly disabled during model load
/// so tool-calling grammar masks stay deterministic.
class LiteRtGemmaModel implements ToolCapableAiModel {
  LiteRtGemmaModel(this.descriptor);

  /// Uniform decoding temperature across sessions to avoid LiteRT-LM#2080
  /// sampler latch mismatches between `generate` and `chatWithTools`.
  static const double _defaultTemperature = 0.3;

  @override
  final AiModelDescriptor descriptor;

  InferenceModel? _model;
  InferenceChat? _chat;
  String? _chatSignature;

  @override
  bool get isLoaded => _model != null;

  @override
  Future<void> load() async {
    if (_model != null) return;
    await LiteRtGemmaRuntime.initialize();
    if (!LiteRtGemmaRuntime.isAvailable) {
      throw AiException(
        'LiteRT-LM runtime could not be started on this device.',
      );
    }

    final filePath = descriptor.filePath;
    final installFilename = descriptor.installFilename;

    if (filePath != null && filePath.isNotEmpty) {
      await LiteRtGemmaRuntime.validateBundleFile(filePath);
      await FlutterEdgeAi.installModel(
        modelType: ModelType.gemma4,
        fileType: ModelFileType.litertlm,
      ).fromFile(filePath).install();
    } else if (descriptor.catalogId == LiteRtGemmaRuntime.gemma4E2bCatalogId) {
      final installed = await LiteRtGemmaRuntime.isGemma4E2bInstalled();
      if (!installed) {
        throw AiException(
          'Gemma 4 E2B is not downloaded yet. Open AI models to download it.',
        );
      }
      final variant = LiteRtLmModels.gemma4E2bIt.generic;
      await FlutterEdgeAi.installModelFromCatalog(variant).install();
    } else if (installFilename != null && installFilename.isNotEmpty) {
      final installed = await LiteRtGemmaRuntime.isManagedModelInstalled(
        installFilename,
      );
      if (!installed) {
        throw AiException(
          '${descriptor.name} is not downloaded yet. Open AI models to download it.',
        );
      }
      // Re-activate the already-downloaded file cleanly without hitting the
      // network (flutter_edge_ai recognizes its own managed path and skips
      // copying).
      final managedPath = await FlutterEdgeAi.getModelPath(installFilename);
      await LiteRtGemmaRuntime.validateBundleFile(managedPath);
      await FlutterEdgeAi.installModel(
        modelType: ModelType.gemma4,
        fileType: ModelFileType.litertlm,
      ).fromFile(managedPath).install();
    } else {
      throw AiException('No model path or install record for ${descriptor.name}.');
    }

    // Prefer GPU on real Android/iOS devices; LiteRT-LM falls back to CPU if
    // GPU initialization is unavailable (e.g. emulators).
    final preferred = (Platform.isAndroid || Platform.isIOS)
        ? PreferredBackend.gpu
        : PreferredBackend.cpu;

    // Disable MTP speculative decoding as a safety guardrail: LiteRT-LM tool
    // calls / grammar constraints conflict with MTP speculative drafters.
    _model = await FlutterEdgeAi.getActiveModel(
      maxTokens: descriptor.contextTokens.clamp(1024, 8192),
      preferredBackend: preferred,
      supportImage: false,
      supportAudio: false,
      enableSpeculativeDecoding: false,
    );
    debugPrint(
      '[LiteRtGemmaModel] loaded ${descriptor.name} '
      '(backend=${_model?.activeBackend})',
    );
  }

  @override
  Stream<AiToken> generate(
    String prompt, {
    int maxTokens = 512,
    double temperature = _defaultTemperature,
    Future<void>? cancelled,
  }) async* {
    await load();
    final model = _model!;
    var isCancelled = false;
    cancelled?.then((_) => isCancelled = true);

    final session = await model.openSession(
      temperature: _defaultTemperature,
      maxOutputTokens: maxTokens,
      enableThinking: false,
    );
    try {
      await session.addQueryChunk(Message.text(text: prompt, isUser: true));
      await for (final token in session.getResponseAsync()) {
        if (isCancelled) break;
        if (token.isNotEmpty) yield token;
      }
    } finally {
      await session.close();
    }
  }

  @override
  Stream<AiAgentEvent> chatWithTools({
    required String userMessage,
    required String systemInstruction,
    required List<Tool> tools,
    required Future<Map<String, dynamic>> Function(
      String name,
      Map<String, dynamic> args,
    )
    onToolCall,
    int maxToolTurns = 8,
    Future<void>? cancelled,
  }) async* {
    await load();
    final model = _model!;
    var isCancelled = false;
    cancelled?.then((_) {
      isCancelled = true;
      unawaited(_chat?.stopGeneration());
    });

    final sig =
        '$systemInstruction|${tools.map((t) => t.name).join(',')}';
    if (_chat == null || _chatSignature != sig) {
      await _chat?.close();
      _chat = await model.openChat(
        modelType: ModelType.gemma4,
        tools: tools,
        supportsFunctionCalls: tools.isNotEmpty,
        toolChoice: tools.isNotEmpty ? ToolChoice.auto : ToolChoice.none,
        systemInstruction: systemInstruction,
        enableThinking: false,
        tokenBuffer: 512,
        temperature: _defaultTemperature,
      );
      _chatSignature = sig;
    }

    final chat = _chat!;
    await chat.addQueryChunk(Message.text(text: userMessage, isUser: true));

    final controller = StreamController<AiAgentEvent>();
    unawaited(() async {
      try {
        await for (final response in chat.generateChatResponseWithTools(
          maxToolTurns: maxToolTurns,
          isCancelled: () => isCancelled,
          onToolCall: (call) async {
            if (!controller.isClosed) {
              controller.add(AiToolStart(call.name, call.args));
            }
            final result = await onToolCall(call.name, call.args);
            if (!controller.isClosed) {
              controller.add(AiToolDone(call.name, result));
            }
            return result;
          },
        )) {
          if (isCancelled) break;
          switch (response) {
            case TextResponse(:final token):
              if (token.isNotEmpty && !controller.isClosed) {
                controller.add(AiTextDelta(token));
              }
            case ThinkingResponse(:final content):
              if (content.isNotEmpty && !controller.isClosed) {
                controller.add(AiThinkingDelta(content));
              }
            case FunctionCallResponse() || ParallelFunctionCallResponse():
              break;
          }
        }
      } catch (e, stack) {
        if (!controller.isClosed) {
          controller.addError(e, stack);
        }
      } finally {
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }());

    yield* controller.stream;
  }

  @override
  Future<void> resetChat() async {
    final chat = _chat;
    _chat = null;
    _chatSignature = null;
    if (chat != null) {
      try {
        await chat.close();
      } catch (_) {}
    }
  }

  @override
  Future<List<double>?> embed(String text) async => null;

  @override
  Future<void> dispose() async {
    await resetChat();
    final model = _model;
    _model = null;
    if (model != null) {
      try {
        await model.close();
      } catch (_) {}
    }
  }
}
