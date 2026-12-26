import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';

import '../models/doc_kind.dart';
import '../services/pdf_core_service.dart';
import '../utils/format_utils.dart';
import '../services/recognized_text_store.dart';
import 'ai_model.dart';

class ScanNeedsText extends AiException {
  ScanNeedsText() : super('Recognize the printed text to ask about this scan.');
}

/// A chunk plus its retrieval score.
class ScoredChunk {
  const ScoredChunk(this.chunk, this.score);
  final AiChunk chunk;
  final double score;
}

/// Retrieval over chunks extracted by DocHelper's Rust engines for ANY
/// supported document (PDF, Word, Spreadsheet, Slides, Text, Archive).
class AiDocumentIndex {
  AiDocumentIndex._(
    this.export,
    this._docFreq,
    this._avgLength, {
    required this.kind,
    this.coverageWarning,
  });

  /// Build an index from a PDF. Throws [AiException] if there is no text layer.
  static Future<AiDocumentIndex> build(
    String pdfPath, {
    String password = '',
    RecognizedText? recognized,
    int maxChars = 1200,
    int overlap = 150,
  }) async {
    final export = await PdfCoreService.exportForAi(
      pdfPath,
      password: password,
      maxChars: maxChars,
      overlap: overlap,
    );
    final kept =
        recognized ??
        (password.isEmpty && export.pages.any((p) => p.trim().isEmpty)
            ? await RecognizedTextStore.load(
                pdfPath,
                pageCount: export.pageCount,
              )
            : RecognizedText.none);
    final chunks = <AiChunk>[];
    final pages = <String>[];
    for (var i = 0; i < export.pages.length; i++) {
      final native = export.pages[i];
      final text = native.trim().isEmpty
          ? kept.pages[i]?.layout?.text ?? native
          : native;
      pages.add(text);
      for (final part in _splitText(text, maxChars, overlap)) {
        chunks.add(
          AiChunk(id: chunks.length, pageStart: i, pageEnd: i, text: part),
        );
      }
    }
    if (chunks.isEmpty) throw ScanNeedsText();
    return _index(
      AiExport(
        schema: export.schema,
        pageCount: export.pageCount,
        title: export.title ?? documentDisplayName(pdfPath),
        author: export.author,
        pages: pages,
        chunks: chunks,
      ),
      DocKind.pdf,
    );
  }

  /// Build an index from ANY supported document format using its Rust engine.
  static Future<AiDocumentIndex> buildAny(
    String path, {
    String password = '',
    RecognizedText? recognized,
    int maxChars = 1200,
    int overlap = 150,
  }) async {
    final kind = DocKind.ofPath(path);
    if (kind == DocKind.pdf) {
      return build(
        path,
        password: password,
        recognized: recognized,
        maxChars: maxChars,
        overlap: overlap,
      );
    }

    final title = documentDisplayName(path);
    final chunks = <AiChunk>[];
    var sectionCount = 1;
    String? warning;

    switch (kind) {
      case DocKind.word:
        if (!WordCore.isAvailable) {
          throw AiException('Native Word engine is not available.');
        }
        final doc = await WordCore.open(path);
        try {
          final plain = await doc.plainTextAsync();
          chunks.addAll(_chunkPlainText(plain, maxChars: maxChars, overlap: overlap));
          sectionCount = math.max(1, chunks.length);
        } finally {
          doc.close();
        }

      case DocKind.sheet:
        if (!SheetCore.isAvailable) {
          throw AiException('Native Spreadsheet engine is not available.');
        }
        final book = await SheetCore.open(path);
        try {
          final info = book.info();
          sectionCount = math.max(1, info.sheets.length);
          var id = 0;
          // Keep sparse sheets and very large workbooks bounded. Every
          // request can still be continued with read_document cursors.
          var remaining = 250000;
          var windows = 256;
          sheets:
          for (var s = 0; s < info.sheets.length; s++) {
            final sheet = info.sheets[s];
            final used = sheet.used;
            if (used == null) continue;
            for (var row = used.r0; row <= used.r1; row += 128) {
              for (var col = used.c0; col <= used.c1; col += 32) {
                final partial = 'Only part of this workbook was indexed. '
                    'Coverage stops in "${sheet.name}" at the window starting at ${cellName(row, col)}.';
                if (windows-- <= 0 || remaining <= 0) {
                  warning = partial;
                  break sheets;
                }
                final win = book.window(s, row, col, math.min(row + 127, used.r1), math.min(col + 31, used.c1));
                final byRow = <int, List<GridCell>>{};
                for (final c in win.cells) {
                  (byRow[c.row] ??= []).add(c);
                }
                for (final r in byRow.keys.toList()..sort()) {
                  final cells = byRow[r]!..sort((a, b) => a.col.compareTo(b.col));
                  final fields = <String>[];
                  var last = cells.first.col;
                  for (final cell in cells) {
                    final field = '${cellName(r, cell.col)}=${cell.text}';
                    last = cell.col;
                    if (field.length > remaining) {
                      fields.add(field.substring(0, remaining));
                      remaining = 0;
                      warning = partial;
                      break;
                    }
                    remaining -= field.length;
                    fields.add(field);
                  }
                  final from = cellName(r, cells.first.col);
                  final to = cellName(r, last);
                  final range = from == to ? from : '$from:$to';
                  for (final part in _splitText(fields.join(' | '), maxChars, overlap)) {
                    chunks.add(
                      AiChunk(
                        id: id++,
                        pageStart: s,
                        pageEnd: s,
                        text: part,
                        sourceLabel: '${sheet.name}!$range',
                      ),
                    );
                  }
                  if (warning != null) break sheets;
                }
                await Future<void>.delayed(Duration.zero);
              }
            }
          }
        } finally {
          book.close();
        }

      case DocKind.slides:
        if (!SlideCore.isAvailable) {
          throw AiException('Native Presentation engine is not available.');
        }
        final deck = await SlideCore.open(path);
        try {
          final info = await deck.infoAsync();
          sectionCount = math.max(1, info.slideCount);
          var id = 0;
          for (var i = 0; i < info.slideCount; i++) {
            final scene = await deck.sceneAsync(i);
            final notes = await deck.notesAsync(i);
            final buf = StringBuffer('Slide ${i + 1}:\n');
            for (final item in scene.items) {
              final textBox = item.text;
              if (textBox == null || textBox.paras.isEmpty) continue;
              final text = textBox.paras
                  .map((p) => p.runs.map((r) => r.text).join())
                  .join('\n')
                  .trim();
              if (text.isNotEmpty) buf.writeln(text);
            }
            if (notes.trim().isNotEmpty) {
              buf.writeln('Notes: ${notes.trim()}');
            }
            final body = buf.toString().trim();
            if (body.isNotEmpty) {
              chunks.add(AiChunk(
                id: id++,
                pageStart: i,
                pageEnd: i,
                text: body,
              ));
            }
          }
        } finally {
          deck.close();
        }

      case DocKind.text:
        String plain;
        if (TextCore.isAvailable) {
          final doc = await TextCore.open(path);
          try {
            plain = await doc.textAsync();
          } finally {
            doc.close();
          }
        } else {
          plain = await File(path).readAsString();
        }
        chunks.addAll(_chunkPlainText(plain, maxChars: maxChars, overlap: overlap));
        sectionCount = math.max(1, chunks.length);

      case DocKind.archive:
        if (!ArchiveCore.isAvailable) {
          throw AiException('Native Archive engine is not available.');
        }
        final listing = await ArchiveCore.listAsync(path);
        if (listing.entries.length > 200) {
          warning = 'Only the first 200 archive entries were indexed.';
        }
        final lines = [
          'Archive (${listing.format.label}, ${listing.entries.length} entries):',
          for (final e in listing.entries.take(200))
            '- ${e.path} (${e.size} bytes)',
        ].join('\n');
        chunks.addAll(_chunkPlainText(lines, maxChars: maxChars, overlap: overlap));
        sectionCount = 1;

      default:
        throw AiException('DocHelper AI cannot read ${kind.label} files yet.');
    }

    if (chunks.isEmpty) {
      chunks.add(
        const AiChunk(
          id: 0,
          pageStart: 0,
          pageEnd: 0,
          text: '(Empty document)',
        ),
      );
    }

    final export = AiExport(
      schema: 'dochelper.ai.v1',
      pageCount: sectionCount,
      title: title,
      author: null,
      pages: [for (final c in chunks) c.text],
      chunks: chunks,
    );
    return _index(export, kind, warning);
  }

  static List<AiChunk> _chunkPlainText(
    String text, {
    required int maxChars,
    required int overlap,
  }) {
    final parts = _splitText(text, maxChars, overlap);
    return [
      for (var i = 0; i < parts.length; i++)
        AiChunk(
          id: i,
          pageStart: i,
          pageEnd: i,
          text: parts[i],
        ),
    ];
  }

  static List<String> _splitText(String text, int maxChars, int overlap) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return const [];
    if (cleaned.length <= maxChars) return [cleaned];
    final out = <String>[];
    var start = 0;
    while (start < cleaned.length) {
      var end = math.min(cleaned.length, start + maxChars);
      if (end < cleaned.length) {
        final nl = cleaned.lastIndexOf('\n', end);
        if (nl > start + maxChars ~/ 2) end = nl;
      }
      final slice = cleaned.substring(start, end).trim();
      if (slice.isNotEmpty) out.add(slice);
      if (end >= cleaned.length) break;
      start = math.max(end - overlap, start + 1);
    }
    return out;
  }

  static AiDocumentIndex _index(AiExport export, DocKind kind, [String? warning]) {
    final docFreq = <String, int>{};
    var totalLength = 0;
    for (final chunk in export.chunks) {
      final terms = tokenize(chunk.text);
      totalLength += terms.length;
      for (final term in terms.toSet()) {
        docFreq[term] = (docFreq[term] ?? 0) + 1;
      }
    }
    final avg = export.chunks.isEmpty ? 1.0 : totalLength / export.chunks.length;
    return AiDocumentIndex._(export, docFreq, avg, kind: kind, coverageWarning: warning);
  }

  final AiExport export;
  final String? coverageWarning;
  final DocKind kind;
  final Map<String, int> _docFreq;
  final double _avgLength;

  final Map<int, List<double>> _embeddings = {};

  List<AiChunk> get chunks => export.chunks;
  int get pageCount => export.pageCount;
  String get title => export.title?.trim().isNotEmpty == true
      ? export.title!.trim()
      : 'Untitled document';

  bool get hasEmbeddings =>
      _embeddings.length == chunks.length && chunks.isNotEmpty;

  Future<void> buildEmbeddings(
    LocalAiModel model, {
    void Function(int done, int total)? onProgress,
  }) async {
    _embeddings.clear();
    for (int i = 0; i < chunks.length; i++) {
      final vector = await model.embed(chunks[i].text);
      if (vector == null) {
        _embeddings.clear();
        return;
      }
      _embeddings[chunks[i].id] = _normalize(vector);
      onProgress?.call(i + 1, chunks.length);
    }
  }

  Future<List<ScoredChunk>> search(
    String query, {
    int limit = 5,
    LocalAiModel? model,
  }) async {
    if (chunks.isEmpty) return const [];

    final lexical = _bm25(query);
    if (!hasEmbeddings || model == null) {
      return _top(lexical, limit);
    }

    final queryVector = await model.embed(query);
    if (queryVector == null) return _top(lexical, limit);
    final q = _normalize(queryVector);

    final blended = <int, double>{};
    final maxLexical = lexical.values.fold<double>(0, math.max);
    for (final chunk in chunks) {
      final dense = _cosine(q, _embeddings[chunk.id]!);
      final lex = maxLexical > 0 ? (lexical[chunk.id] ?? 0) / maxLexical : 0.0;
      blended[chunk.id] = dense * 0.7 + lex * 0.3;
    }
    return _top(blended, limit);
  }

  List<AiChunk> chunksForPage(int page) =>
      chunks.where((c) => page >= c.pageStart && page <= c.pageEnd).toList();

  List<ScoredChunk> _top(Map<int, double> scores, int limit) {
    final byId = {for (final c in chunks) c.id: c};
    final ranked = scores.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ranked
        .take(limit)
        .map((e) => ScoredChunk(byId[e.key]!, e.value))
        .toList();
  }

  Map<int, double> _bm25(String query, {double k1 = 1.5, double b = 0.75}) {
    final queryTerms = tokenize(query);
    final n = chunks.length;
    final scores = <int, double>{};

    for (final chunk in chunks) {
      final terms = tokenize(chunk.text);
      final length = terms.length;
      if (length == 0) continue;
      final freq = <String, int>{};
      for (final t in terms) {
        freq[t] = (freq[t] ?? 0) + 1;
      }

      double score = 0;
      for (final term in queryTerms) {
        final f = freq[term];
        if (f == null) continue;
        final df = _docFreq[term] ?? 0;
        final idf = math.log(1 + (n - df + 0.5) / (df + 0.5));
        score +=
            idf * (f * (k1 + 1)) / (f + k1 * (1 - b + b * length / _avgLength));
      }
      if (score > 0) scores[chunk.id] = score;
    }
    return scores;
  }

  static List<double> _normalize(List<double> v) {
    final norm = math.sqrt(v.fold<double>(0, (s, x) => s + x * x));
    if (norm == 0) return v;
    return [for (final x in v) x / norm];
  }

  static double _cosine(List<double> a, List<double> b) {
    final len = math.min(a.length, b.length);
    double dot = 0;
    for (int i = 0; i < len; i++) {
      dot += a[i] * b[i];
    }
    return dot;
  }
}

const Set<String> _stopWords = {
  'a', 'an', 'and', 'are', 'as', 'at', 'be', 'but', 'by', 'for', 'from', 'has',
  'have', 'he', 'her', 'his', 'how', 'i', 'in', 'is', 'it', 'its', 'of', 'on',
  'or', 'she', 'that', 'the', 'their', 'them', 'there', 'these', 'they', 'this',
  'to', 'was', 'were', 'what', 'when', 'where', 'which', 'who', 'will', 'with',
  'you', 'your',
};

List<String> tokenize(String text) {
  return RegExp(r"[\p{L}\p{N}][\p{L}\p{M}\p{N}'\-]*", unicode: true)
      .allMatches(text.toLowerCase())
      .map((m) => m.group(0)!)
      .where((t) => t.length > 1 && !_stopWords.contains(t))
      .toList();
}

List<String> splitSentences(String text) {
  return text
      .replaceAll(RegExp(r'\s+'), ' ')
      .split(RegExp(r'(?<=[.!?])\s+(?=[A-Z0-9"“])'))
      .map((s) => s.trim())
      .where((s) => s.length > 25)
      .toList();
}
