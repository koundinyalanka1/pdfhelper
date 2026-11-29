/// The seam an on-device model plugs into.
///
/// Nothing in the app calls a model directly — everything goes through
/// [LocalAiModel] (and [ToolCapableAiModel] for tool-calling runtimes such as
/// Gemma 4 E2B over LiteRT-LM).
library;

import 'dart:async';

import 'package:flutter_edge_ai/flutter_edge_ai.dart' show Tool;

/// What a model file on disk claims to be.
class AiModelDescriptor {
  const AiModelDescriptor({
    required this.id,
    required this.name,
    required this.runtime,
    this.filePath,
    this.installFilename,
    this.sizeBytes = 0,
    this.contextTokens = 4096,
    this.quantization = '',
    this.requiresDownload = false,
    this.catalogId,
    this.version,
    this.sourceLabel,
  });

  /// Stable id, e.g. `builtin.extractive` or `litertlm.dochelper-gemma-4-e2b`.
  final String id;
  final String name;

  /// Which [AiRuntime] can execute this file.
  final AiRuntime runtime;

  /// Absolute path to the weights. `null` for built-in or runtime-managed models.
  final String? filePath;

  /// Filename inside the runtime's managed storage (e.g. for Firebase Storage
  /// or catalog downloads managed by `flutter_edge_ai`).
  final String? installFilename;
  final int sizeBytes;

  /// Usable context window, in tokens — bounds how many retrieved chunks the
  /// prompt builder is allowed to include.
  final int contextTokens;
  final String quantization;
  final bool requiresDownload;

  /// Optional catalog model ID when installed via `flutter_edge_ai`'s catalog
  /// (e.g. `gemma-4-e2b-it`).
  final String? catalogId;

  /// Optional semantic version string (e.g. `1.0.0`).
  final String? version;

  /// Optional human-readable origin badge (e.g. `DocHelper Fine-tuned`).
  final String? sourceLabel;

  bool get isBuiltIn => runtime == AiRuntime.builtIn;

  AiModelDescriptor copyWith({
    String? filePath,
    String? installFilename,
    int? sizeBytes,
    String? version,
    String? sourceLabel,
  }) => AiModelDescriptor(
    id: id,
    name: name,
    runtime: runtime,
    filePath: filePath ?? this.filePath,
    installFilename: installFilename ?? this.installFilename,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    contextTokens: contextTokens,
    quantization: quantization,
    requiresDownload: requiresDownload,
    catalogId: catalogId,
    version: version ?? this.version,
    sourceLabel: sourceLabel ?? this.sourceLabel,
  );
}

/// Execution backends the app knows how to talk to.
enum AiRuntime {
  /// No weights — deterministic extractive summarisation + retrieval.
  builtIn,

  /// Google LiteRT-LM (`.litertlm` bundles, e.g. Gemma 4 E2B on Android & iOS).
  liteRtLm,

  /// llama.cpp-style GGUF generation over dart:ffi.
  gguf,

  /// MediaPipe LLM Inference (`.task` bundles).
  mediaPipe,

  /// ONNX Runtime.
  onnx,
}

extension AiRuntimeLabel on AiRuntime {
  String get label => switch (this) {
    AiRuntime.builtIn => 'Built-in (no download)',
    AiRuntime.liteRtLm => 'LiteRT-LM (Gemma 4)',
    AiRuntime.gguf => 'GGUF / llama.cpp',
    AiRuntime.mediaPipe => 'MediaPipe LLM',
    AiRuntime.onnx => 'ONNX Runtime',
  };

  /// File extensions [AiModelStore] will accept for this runtime.
  List<String> get extensions => switch (this) {
    AiRuntime.builtIn => const [],
    AiRuntime.liteRtLm => const ['litertlm'],
    AiRuntime.gguf => const ['gguf'],
    AiRuntime.mediaPipe => const ['task', 'bin'],
    AiRuntime.onnx => const ['onnx'],
  };
}

/// A streamed token from [LocalAiModel.generate].
typedef AiToken = String;

/// Events emitted during a tool-calling agent turn.
sealed class AiAgentEvent {
  const AiAgentEvent();
}

/// Incremental text token from the assistant.
class AiTextDelta extends AiAgentEvent {
  const AiTextDelta(this.token);
  final String token;
}

/// Incremental hidden/optional reasoning token from the model.
class AiThinkingDelta extends AiAgentEvent {
  const AiThinkingDelta(this.text);
  final String text;
}

/// The model invoked a DocHelper tool.
class AiToolStart extends AiAgentEvent {
  const AiToolStart(this.name, this.args);
  final String name;
  final Map<String, dynamic> args;
}

/// A DocHelper tool finished executing.
class AiToolDone extends AiAgentEvent {
  const AiToolDone(this.name, this.result);
  final String name;
  final Map<String, dynamic> result;
}

/// The contract every on-device model implements.
abstract class LocalAiModel {
  AiModelDescriptor get descriptor;

  /// `true` once [load] has completed successfully.
  bool get isLoaded;

  /// Load weights into memory. Must be idempotent and safe to call twice.
  Future<void> load();

  /// Generate a completion for [prompt].
  ///
  /// Implementations should honour [maxTokens] and stop early when
  /// [cancelled] completes so the UI can abort a long generation.
  Stream<AiToken> generate(
    String prompt, {
    int maxTokens = 512,
    double temperature = 0.2,
    Future<void>? cancelled,
  });

  /// Optional dense embedding for semantic retrieval.
  ///
  /// Returning `null` (the default) tells [AiDocumentIndex] to stay on its
  /// lexical BM25 retriever, so retrieval works with or without an embedder.
  Future<List<double>?> embed(String text) async => null;

  /// Release weights. Called when the user switches models or leaves AI.
  Future<void> dispose();
}

/// Extended contract for models that support multi-turn conversations and
/// native tool calling (such as Gemma 4 E2B via LiteRT-LM).
abstract class ToolCapableAiModel extends LocalAiModel {
  /// Stream one conversational turn, automatically executing any tool calls
  /// emitted by the model and feeding their results back until the model
  /// produces its final answer.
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
  });

  /// Reset the ongoing multi-turn conversation / KV cache.
  Future<void> resetChat();
}

/// Maps an [AiRuntime] to the factory that can build it.
class AiRuntimeRegistry {
  AiRuntimeRegistry._();

  static final Map<AiRuntime, LocalAiModel Function(AiModelDescriptor)>
  _factories = {};

  static void register(
    AiRuntime runtime,
    LocalAiModel Function(AiModelDescriptor) factory,
  ) {
    _factories[runtime] = factory;
  }

  static bool supports(AiRuntime runtime) => _factories.containsKey(runtime);

  /// Runtimes with a registered factory.
  static List<AiRuntime> get available => _factories.keys.toList();

  /// Build a model for [descriptor], or `null` when its runtime has no
  /// factory registered yet.
  static LocalAiModel? create(AiModelDescriptor descriptor) =>
      _factories[descriptor.runtime]?.call(descriptor);
}

/// Raised when an AI operation cannot proceed.
class AiException implements Exception {
  AiException(this.message);
  final String message;
  @override
  String toString() => message;
}
