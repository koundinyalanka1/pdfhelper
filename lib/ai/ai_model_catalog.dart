import 'dart:convert';
import 'dart:io';

import 'ai_model.dart';

/// Describes a downloadable release of DocHelper's custom fine-tuned
/// Gemma 4 E2B `.litertlm` model (hosted on Firebase Storage or any HTTPS URL).
class DocHelperModelRelease {
  const DocHelperModelRelease({
    required this.modelId,
    required this.name,
    required this.version,
    required this.filename,
    required this.downloadUrl,
    this.quantization = 'INT4 QAT',
    this.contextTokens = 4096,
    this.sizeBytes = 0,
    this.sha256 = '',
    this.visionEnabled = false,
  });

  final String modelId;
  final String name;
  final String version;
  final String filename;
  final String downloadUrl;
  final String quantization;
  final int contextTokens;
  final int sizeBytes;
  final String sha256;
  final bool visionEnabled;

  bool get hasDownloadUrl => DocHelperAiCatalog.isValidDownloadUrl(downloadUrl);

  AiModelDescriptor toDescriptor({String? filePath, int? actualSizeBytes}) =>
      AiModelDescriptor(
        id: modelId,
        name: name,
        runtime: AiRuntime.liteRtLm,
        filePath: filePath,
        installFilename: filename,
        sizeBytes: actualSizeBytes ?? sizeBytes,
        contextTokens: contextTokens,
        quantization: quantization,
        requiresDownload: true,
        version: version,
        sourceLabel: 'DocHelper Fine-tuned',
      );
}

/// Central configuration for DocHelper's custom fine-tuned Gemma 4 E2B model
/// distribution (Firebase Storage direct URL or JSON manifest).
///
/// ## Wiring Firebase Storage later
/// Upload the exported `dochelper-gemma4-e2b-v1.litertlm` (and optionally the
/// generated `model_manifest.json`) from `ml/gemma4_e2b/export_litertlm.sh` to
/// your Firebase Storage bucket (e.g. `ai_models/`), then either:
/// 1. Paste the Firebase Storage download URL into [_defaultManifestUrl] (for
///    OTA model updates without an app release) or [_defaultDirectDownloadUrl],
///    OR
/// 2. Pass `--dart-define=DOCHELPER_AI_MANIFEST_URL=...` /
///    `--dart-define=DOCHELPER_AI_MODEL_URL=...` at build time.
class DocHelperAiCatalog {
  DocHelperAiCatalog._();

  static const String manifestSchema = 'dochelper.ai.manifest.v1';

  /// Stable descriptor ID for DocHelper's fine-tuned Gemma 4 E2B model.
  static const String customModelId = 'litertlm.dochelper-gemma-4-e2b';

  /// Standardized filename produced by `ml/gemma4_e2b/export_litertlm.sh`.
  static const String defaultFilename = 'dochelper-gemma4-e2b-v1.litertlm';

  /// Firebase Storage HTTPS URL to `model_manifest.json`.
  /// When set, the app fetches the latest URL, version, exact byte size, and
  /// SHA-256 directly from Firebase Storage so you can publish model updates
  /// without releasing a new app binary.
  static const String _defaultManifestUrl =
      'https://firebasestorage.googleapis.com/v0/b/pdfhelper.firebasestorage.app/'
      'o/ai_models%2Fmodel_manifest.json?alt=media';

  /// Direct Firebase Storage HTTPS download URL to the `.litertlm` bundle
  /// (fallback if the manifest cannot be reached or leaves `download_url` empty).
  static const String _defaultDirectDownloadUrl =
      'https://firebasestorage.googleapis.com/v0/b/pdfhelper.firebasestorage.app/'
      'o/ai_models%2Fdochelper-gemma4-e2b-v1.litertlm?alt=media';

  /// Exact byte size and SHA-256 matching [_defaultDirectDownloadUrl].
  static const int _defaultExpectedSizeBytes = 2643034112;
  static const String _defaultExpectedSha256 =
      '02fea60b08a3f73b8322d13f4e32a87ea0fbb2482113708d21b215bc4f2fb306';

  static const String manifestUrl = String.fromEnvironment(
    'DOCHELPER_AI_MANIFEST_URL',
    defaultValue: _defaultManifestUrl,
  );

  static const String directDownloadUrl = String.fromEnvironment(
    'DOCHELPER_AI_MODEL_URL',
    defaultValue: _defaultDirectDownloadUrl,
  );

  static const int directExpectedSizeBytes = int.fromEnvironment(
    'DOCHELPER_AI_MODEL_SIZE_BYTES',
    defaultValue: _defaultExpectedSizeBytes,
  );

  static const String directExpectedSha256 = String.fromEnvironment(
    'DOCHELPER_AI_MODEL_SHA256',
    defaultValue: _defaultExpectedSha256,
  );

  /// True when Firebase Storage hosting (manifest or direct URL) is configured.
  static bool get isFirebaseHostingConfigured =>
      isValidDownloadUrl(manifestUrl) || isValidDownloadUrl(directDownloadUrl);

  /// Built-in static release config (used directly when [directDownloadUrl] is
  /// set, or as display metadata before Firebase Storage is connected).
  static DocHelperModelRelease get defaultRelease => const DocHelperModelRelease(
    modelId: customModelId,
    name: 'DocHelper Gemma 4 E2B',
    version: '1.0.0',
    filename: defaultFilename,
    downloadUrl: directDownloadUrl,
    quantization: 'INT4 QAT',
    contextTokens: 4096,
    sizeBytes: directExpectedSizeBytes,
    sha256: directExpectedSha256,
    visionEnabled: false,
  );

  /// Validate a model or manifest download URL.
  ///
  /// Production releases require `https://`. When [allowInsecureLocal] is true
  /// (e.g. developer testing from a LAN file server), `http://` is permitted.
  static bool isValidDownloadUrl(
    String raw, {
    bool allowInsecureLocal = false,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.scheme == 'https') return true;
    if (allowInsecureLocal && uri.scheme == 'http') return true;
    return false;
  }

  /// Resolve the active DocHelper custom model release.
  ///
  /// Fetches the remote Firebase Storage manifest when [manifestUrl] is
  /// configured; otherwise returns [defaultRelease].
  static Future<DocHelperModelRelease> resolveRelease({
    String? overrideManifestUrl,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final url = (overrideManifestUrl ?? manifestUrl).trim();
    if (!isValidDownloadUrl(url)) {
      return defaultRelease;
    }
    return fetchManifest(url, timeout: timeout);
  }

  /// Download and parse a `model_manifest.json` hosted on Firebase Storage.
  static Future<DocHelperModelRelease> fetchManifest(
    String url, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (!isValidDownloadUrl(url)) {
      throw AiException('Manifest URL must be a valid HTTPS link.');
    }
    final uri = Uri.parse(url.trim());
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AiException(
          'Could not reach AI model manifest (HTTP ${response.statusCode}).',
        );
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > 128 * 1024) {
          throw AiException('AI model manifest is unexpectedly large.');
        }
      }
      return parseManifestJson(
        utf8.decode(bytes),
        manifestSourceUrl: url.trim(),
      );
    } on AiException {
      rethrow;
    } catch (e) {
      throw AiException('Failed to fetch AI model manifest: $e');
    } finally {
      client.close(force: true);
    }
  }

  /// Parse and strictly validate a `model_manifest.json` string.
  ///
  /// When [manifestSourceUrl] points to a Firebase Storage object (e.g.
  /// `.../o/ai_models%2Fmodel_manifest.json?alt=media`) and `download_url` is
  /// omitted or empty, the sibling `.litertlm` URL in the same Firebase
  /// Storage folder is derived automatically.
  static DocHelperModelRelease parseManifestJson(
    String raw, {
    String? manifestSourceUrl,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      throw AiException('Invalid AI model manifest JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw AiException('AI model manifest must be a JSON object.');
    }

    final schema = (decoded['schema'] as String? ?? '').trim();
    if (schema.isNotEmpty && schema != manifestSchema) {
      throw AiException('Unsupported AI model manifest schema: $schema');
    }

    final filename = (decoded['filename'] as String? ?? defaultFilename).trim();
    if (!_isSafeLitertlmFilename(filename)) {
      throw AiException('Invalid model filename in manifest: $filename');
    }

    var downloadUrl = (decoded['download_url'] as String? ?? '').trim();
    if (downloadUrl.isEmpty && manifestSourceUrl != null) {
      downloadUrl =
          deriveFirebaseSiblingUrl(manifestSourceUrl, filename) ?? '';
    }
    if (!isValidDownloadUrl(downloadUrl)) {
      throw AiException(
        'AI model manifest is missing a valid HTTPS download_url.',
      );
    }

    final sha256 = (decoded['sha256'] as String? ?? '').trim().toLowerCase();
    if (sha256.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw AiException('Invalid SHA-256 checksum in manifest.');
    }

    final rawSize = decoded['size_bytes'];
    final sizeBytes = rawSize is int
        ? rawSize
        : (rawSize is num ? rawSize.toInt() : 0);
    if (sizeBytes < 0) {
      throw AiException('Invalid negative size_bytes in manifest.');
    }

    final rawCtx = decoded['context_tokens'];
    final contextTokens =
        (rawCtx is int ? rawCtx : (rawCtx is num ? rawCtx.toInt() : 4096))
            .clamp(1024, 8192);

    final rawModelId = (decoded['model_id'] as String? ?? '').trim();
    final rawName = (decoded['name'] as String? ?? '').trim();
    final rawVersion = (decoded['version'] as String? ?? '').trim();
    final rawQuant = (decoded['quantization'] as String? ?? '').trim();

    return DocHelperModelRelease(
      modelId: rawModelId.isEmpty ? customModelId : rawModelId,
      name: rawName.isEmpty ? 'DocHelper Gemma 4 E2B' : rawName,
      version: rawVersion.isEmpty ? '1.0.0' : rawVersion,
      filename: filename,
      downloadUrl: downloadUrl,
      quantization: rawQuant.isEmpty ? 'INT4 QAT' : rawQuant,
      contextTokens: contextTokens,
      sizeBytes: sizeBytes,
      sha256: sha256,
      visionEnabled: decoded['vision_enabled'] == true,
    );
  }

  /// Derive a sibling Firebase Storage media URL for [siblingFilename] inside
  /// the same folder as [manifestUrl], or `null` if [manifestUrl] is not a
  /// Firebase Storage `.../o/<object>` HTTPS link.
  static String? deriveFirebaseSiblingUrl(
    String manifestUrl,
    String siblingFilename,
  ) {
    if (!_isSafeLitertlmFilename(siblingFilename)) return null;
    final uri = Uri.tryParse(manifestUrl.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'firebasestorage.googleapis.com') {
      return null;
    }
    final marker = '/o/';
    final idx = uri.path.indexOf(marker);
    if (idx < 0) return null;
    final prefix = uri.path.substring(0, idx + marker.length);
    final encodedObject = uri.path.substring(idx + marker.length);
    final decodedObject = Uri.decodeComponent(encodedObject);
    final slash = decodedObject.lastIndexOf('/');
    final dir = slash >= 0 ? decodedObject.substring(0, slash + 1) : '';
    final siblingObject = Uri.encodeComponent('$dir$siblingFilename');
    return 'https://${uri.host}$prefix$siblingObject?alt=media';
  }

  /// Build a safe install filename from a user-entered download URL (including
  /// Firebase Storage URLs whose path contains `%2F`-encoded object names).
  static String filenameFromUrl(String url, {String fallback = defaultFilename}) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return fallback;
    final decodedPath = Uri.decodeComponent(uri.path);
    final last = decodedPath
        .split(RegExp(r'[/\\]'))
        .where((s) => s.isNotEmpty)
        .lastOrNull;
    if (last != null && _isSafeLitertlmFilename(last)) {
      return last;
    }
    return fallback;
  }

  static bool _isSafeLitertlmFilename(String name) {
    if (name.isEmpty ||
        name.contains('/') ||
        name.contains(r'\') ||
        name.contains('..')) {
      return false;
    }
    return name.toLowerCase().endsWith('.litertlm');
  }
}

extension<T> on Iterable<T> {
  T? get lastOrNull => isEmpty ? null : last;
}
