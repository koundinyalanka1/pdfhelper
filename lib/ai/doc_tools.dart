import 'dart:convert';
import 'dart:io';

import 'package:flutter_archive_core/flutter_archive_core.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show Tool;
import 'package:flutter_pdf_core/flutter_pdf_core.dart'
    show PdfCompressLevel, PdfMetadata;
import 'package:flutter_sheet_core/flutter_sheet_core.dart';
import 'package:flutter_slide_core/flutter_slide_core.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:flutter_word_core/flutter_word_core.dart';
import 'package:path_provider/path_provider.dart';

import '../models/doc_kind.dart';
import '../services/document_save_service.dart';
import '../services/export_fonts.dart';
import '../services/library_service.dart';
import '../services/pdf_core_service.dart';
import '../services/public_pdf_save_service.dart';
import '../utils/file_naming.dart';
import '../utils/format_utils.dart';
import 'sha256_file.dart';
import 'web_search_tool.dart';

part 'document_change.dart';

/// DocHelper's native Rust-engine + web-search tool suite exposed to Gemma 4.
///
/// Tool names, parameter names, and enums mirror
/// `ml/gemma4_e2b/prepare_e2b_assets.py` 1-to-1 so models fine-tuned with our
/// dataset invoke the exact same schemas.
class DocHelperTools {
  DocHelperTools._();

  static const String systemPrompt =
      'You are DocHelper AI, a helpful multilingual on-device office assistant. '
      'You can chat naturally in the user\'s language, summarize and answer questions '
      'about documents (PDF, Word, Excel, PowerPoint, Text, Markdown, JSON, Archives), '
      'edit and create files using the DocHelper Rust engine tools, and search the web '
      'when web search tools are available.\n'
      'Rules:\n'
      '- Always reply in the same language the user used unless asked otherwise.\n'
      '- Use the supplied path and excerpts for the open document. Use list_files to locate '
      'other files and read_document or search_document for missing evidence. '
      'Never invent file paths or document contents.\n'
      '- Before editing a specific Word paragraph or slide shape, read the document first '
      'to get its exact id.\n'
      '- Report tool results clearly, including the saved file path and any warnings.';

  /// Tool declarations passed to Gemma 4 / LiteRT-LM.
  static List<Tool> declarations({required bool enableWebSearch}) => [
    ..._docTools,
    if (enableWebSearch) ..._webTools,
  ];

  static final List<Tool> _docTools = [
    const Tool(
      name: 'list_files',
      description:
          'List documents stored in the user\'s DocHelper library. Use this '
          'when the user refers to a file by partial name or asks what files exist.',
      parameters: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'Optional case-insensitive filename filter.',
          },
          'kind': {
            'type': 'string',
            'enum': ['pdf', 'word', 'sheet', 'slides', 'text', 'archive'],
            'description': 'Optional document kind filter.',
          },
          'limit': {
            'type': 'integer',
            'description': 'Maximum number of files to return (default 20).',
          },
        },
      },
    ),
    const Tool(
      name: 'read_document',
      description:
          'Read text, metadata, and structure from any supported document '
          '(PDF, Word, Excel/CSV/ODS, PowerPoint/ODP, Text/Markdown/JSON, or ZIP/TAR) '
          'using DocHelper\'s native Rust engines.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': 'Absolute path to the document.',
          },
          'max_chars': {
            'type': 'integer',
            'description': 'Maximum characters to return (default 4000).',
          },
          'cursor': {
            'type': 'string',
            'description':
                'Pass next_cursor from a previous read with the same path, sheet and range.',
          },
          'page_range': {
            'type': 'string',
            'description':
                'Optional 1-based page/slide range, e.g. "1-3" or "2".',
          },
          'sheet_name': {
            'type': 'string',
            'description': 'Optional worksheet name for spreadsheets.',
          },
        },
        'required': ['path'],
      },
    ),
    const Tool(
      name: 'search_document',
      description:
          'Search for text inside a PDF, Word, spreadsheet, presentation, or text '
          'document using DocHelper\'s Rust engines and return matching locations.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': 'Absolute path to the document.',
          },
          'query': {'type': 'string', 'description': 'Text to search for.'},
          'match_case': {
            'type': 'boolean',
            'description': 'Whether search is case-sensitive (default false).',
          },
        },
        'required': ['path', 'query'],
      },
    ),
    const Tool(
      name: 'word_edit',
      description:
          'Edit, create, or export Word/ODT documents (.docx, .odt, .rtf, .doc, .wps) '
          'in place using the Rust word engine.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': [
              'replace_all',
              'set_paragraph',
              'append_paragraph',
              'delete_block',
              'insert_table',
              'create',
              'export_pdf',
            ],
            'description': 'Operation to perform on the Word document.',
          },
          'path': {'type': 'string', 'description': 'Absolute file path.'},
          'find': {'type': 'string', 'description': 'Text to find.'},
          'replace': {'type': 'string', 'description': 'Replacement text.'},
          'match_case': {'type': 'boolean'},
          'para_id': {'type': 'integer', 'description': 'Paragraph/block ID.'},
          'text': {'type': 'string', 'description': 'Paragraph text.'},
          'style': {'type': 'string', 'description': 'Optional style ID.'},
          'rows': {'type': 'integer'},
          'cols': {'type': 'integer'},
          'paragraphs': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    const Tool(
      name: 'sheet_edit',
      description:
          'Edit, create, recalculate, or export spreadsheets (.xlsx, .ods, .csv, .xls, .et) '
          'using the Rust spreadsheet engine.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': [
              'set_cells',
              'insert_rows',
              'delete_rows',
              'insert_cols',
              'delete_cols',
              'add_sheet',
              'rename_sheet',
              'create',
              'export_pdf',
            ],
          },
          'path': {'type': 'string'},
          'sheet_index': {
            'type': 'integer',
            'description':
                'Zero-based. Required for edits to an existing sheet in a multi-sheet workbook.',
          },
          'as_xlsx': {
            'type': 'boolean',
            'description':
                'Save edits to CSV or TSV as a new Excel workbook, preserving Unicode.',
          },
          'cells': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'ref': {'type': 'string'},
                'value': {'type': 'string'},
              },
              'required': ['ref', 'value'],
            },
          },
          'at': {'type': 'integer'},
          'count': {'type': 'integer'},
          'name': {'type': 'string'},
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    const Tool(
      name: 'slide_edit',
      description:
          'Edit, create, reorder, or export presentations (.pptx, .odp, .ppt, .dps) '
          'using the Rust presentation engine.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': [
              'set_shape_text',
              'add_text_box',
              'add_slide',
              'delete_slide',
              'move_slide',
              'set_notes',
              'create',
              'export_pdf',
            ],
          },
          'path': {'type': 'string'},
          'slide_index': {'type': 'integer'},
          'shape_id': {'type': 'integer'},
          'paragraphs': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'text': {'type': 'string'},
          'title': {'type': 'string'},
          'to_index': {'type': 'integer'},
          'slides': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'title': {'type': 'string'},
                'body': {'type': 'string'},
                'notes': {'type': 'string'},
              },
            },
          },
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    const Tool(
      name: 'text_edit',
      description:
          'Edit, format JSON, or create plain text, Markdown, HTML, CSV, YAML, or JSON files '
          'using the Rust text engine while preserving encoding and line endings.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': [
              'replace_all',
              'set_text',
              'append',
              'format_json',
              'create',
            ],
          },
          'path': {'type': 'string'},
          'find': {'type': 'string'},
          'replace': {'type': 'string'},
          'match_case': {'type': 'boolean'},
          'text': {'type': 'string'},
          'indent': {'type': 'integer'},
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    const Tool(
      name: 'pdf_edit',
      description:
          'Modify PDF files using the Rust PDF engine: merge, extract pages, delete pages, '
          'rotate pages, reorder pages, compress, update metadata, or password-protect.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': [
              'merge',
              'extract_pages',
              'delete_pages',
              'rotate_pages',
              'reorder_pages',
              'compress',
              'set_metadata',
              'protect',
            ],
          },
          'path': {'type': 'string'},
          'paths': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'pages': {'type': 'string'},
          'degrees': {
            'type': 'integer',
            'enum': [90, 180, 270],
          },
          'order': {'type': 'string'},
          'level': {
            'type': 'string',
            'enum': ['light', 'recommended', 'strong'],
          },
          'title': {'type': 'string'},
          'author': {'type': 'string'},
          'subject': {'type': 'string'},
          'user_password': {'type': 'string'},
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    const Tool(
      name: 'archive_edit',
      description:
          'Extract an archive (.zip, .tar, .gz, .tar.gz) or create a new ZIP archive '
          'using the Rust archive engine.',
      parameters: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['extract_all', 'create_zip'],
          },
          'path': {'type': 'string'},
          'paths': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'output_name': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
  ];

  static final List<Tool> _webTools = [
    const Tool(
      name: 'web_search',
      description:
          'Search the internet using DuckDuckGo and Wikipedia for current facts, '
          'definitions, rates, or reference information.',
      parameters: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': 'Search query string.'},
          'max_results': {'type': 'integer'},
        },
        'required': ['query'],
      },
    ),
    const Tool(
      name: 'fetch_webpage',
      description:
          'Fetch a public webpage URL and return its clean readable text content.',
      parameters: {
        'type': 'object',
        'properties': {
          'url': {'type': 'string', 'description': 'HTTP or HTTPS URL.'},
          'max_chars': {'type': 'integer'},
        },
        'required': ['url'],
      },
    ),
  ];

  /// Execute one tool invocation from the LLM.
  static Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> args, {
    bool allowWebSearch = false,
    String? activeDocumentPath,
    String activePassword = '',
    ConfirmDocumentChange? confirmEdit,
    bool Function()? isCurrent,
    String saveLocation = 'Downloads',
    AiExport? activePdf,
  }) async {
    try {
      _EditRequest? request;
      if (name.endsWith('_edit')) {
        // Snapshot the exact values being reviewed before any async work.
        args = jsonDecode(jsonEncode(args)) as Map<String, dynamic>;
        _validateEdit(name, args);
        const editors = {
          'word_edit': DocKind.word,
          'sheet_edit': DocKind.sheet,
          'slide_edit': DocKind.slides,
          'text_edit': DocKind.text,
        };
        if (editors.containsKey(name) &&
            !const {'create', 'export_pdf'}.contains(args['action'])) {
          final source = await _resolvePathAsync(args, activeDocumentPath);
          if (source == null || !await File(source).exists()) {
            throw const _ToolProblem('Choose an existing document to edit.');
          }
          final path = await File(source).resolveSymbolicLinks();
          if (DocKind.ofPath(path) != editors[name]) {
            throw const _ToolProblem(
              'The tool does not match this type of document.',
            );
          }
          args['path'] = path;
          request = _EditRequest(
            path,
            await Sha256Digest.hashFile(path),
            args,
            confirmEdit,
            isCurrent,
          );
        }
      }
      final result = switch (name) {
        'list_files' => await _listFiles(args),
        'read_document' => await _readDocument(
          args,
          activeDocumentPath: activeDocumentPath,
          activePassword: activePassword,
          activePdf: activePdf,
        ),
        'search_document' => await _searchDocument(
          args,
          activeDocumentPath: activeDocumentPath,
          activePassword: activePassword,
          activePdf: activePdf,
        ),
        'word_edit' => await _wordEdit(
          args,
          request: request,
          activeDocumentPath: activeDocumentPath,
        ),
        'sheet_edit' => await _sheetEdit(
          args,
          request: request,
          activeDocumentPath: activeDocumentPath,
        ),
        'slide_edit' => await _slideEdit(
          args,
          request: request,
          activeDocumentPath: activeDocumentPath,
        ),
        'text_edit' => await _textEdit(
          args,
          request: request,
          activeDocumentPath: activeDocumentPath,
        ),
        'pdf_edit' => await _pdfEdit(
          args,
          activeDocumentPath: activeDocumentPath,
          activePassword: activePassword,
        ),
        'archive_edit' => await _archiveEdit(
          args,
          activeDocumentPath: activeDocumentPath,
        ),
        'web_search' =>
          allowWebSearch
              ? await WebSearchTool.search(
                  _str(args['query']) ?? '',
                  maxResults: _int(args['max_results']) ?? 5,
                )
              : const {
                  'ok': false,
                  'error':
                      'Web search is turned off. Ask the user to enable the Web search toggle.',
                },
        'fetch_webpage' =>
          allowWebSearch
              ? await WebSearchTool.fetchWebpage(
                  _str(args['url']) ?? '',
                  maxChars: (_int(args['max_chars']) ?? 3000).clamp(200, 6000),
                )
              : const {
                  'ok': false,
                  'error':
                      'Web search is turned off. Ask the user to enable the Web search toggle.',
                },
        _ => {'ok': false, 'error': 'Unknown tool: $name'},
      };
      final saved = result['saved_path'];
      if (saved is! String) return result;
      return {...result, ...await publishSavedFile(saved, saveLocation)};
    } on _ToolProblem catch (e) {
      return {
        'ok': false,
        'tool': name,
        'error': e.message,
        if (e.choices != null) 'choices': e.choices,
      };
    } catch (e) {
      return {'ok': false, 'tool': name, 'error': '$e'};
    }
  }

  // ----------------------------------------------------------------- helpers

  static String _paraText(ParaBlock para) =>
      para.inlines.whereType<TextInline>().map((t) => t.text).join();

  static String? _str(Object? v) => v is String ? v : v?.toString();
  static int? _int(Object? v) =>
      v is int ? v : (v is num ? v.toInt() : int.tryParse('${v ?? ''}'));
  static bool _bool(Object? v, [bool fallback = false]) =>
      v is bool ? v : fallback;

  static String? _resolvePath(Map<String, dynamic> args, String? fallback) {
    final p = _str(args['path'])?.trim();
    if (p != null && p.isNotEmpty) return p;
    return fallback;
  }

  /// Resolve a document path, transparently matching bare filenames (e.g.
  /// `"Q4_Report.pdf"`) against the DocHelper library when a small on-device
  /// model skips `list_files`.
  static Future<String?> _resolvePathAsync(
    Map<String, dynamic> args,
    String? fallback,
  ) async {
    final raw = _resolvePath(args, fallback);
    if (raw == null || raw.isEmpty) return null;
    if (!raw.contains('/') && !raw.contains(r'\')) {
      final needle = raw.toLowerCase();
      var entries = LibraryService.lastResult ?? const <LibraryEntry>[];
      if (entries.isEmpty) {
        try {
          entries = await LibraryService.scan();
        } catch (_) {
          entries = const [];
        }
      }
      // A just-opened attachment may not be in the cached library yet.
      final matches = <String>{};
      if (fallback != null &&
          documentDisplayName(fallback).toLowerCase() == needle &&
          await File(fallback).exists()) {
        matches.add(fallback);
      }
      for (final e in entries) {
        if (e.name.toLowerCase() == needle && await File(e.path).exists()) {
          matches.add(e.path);
        }
      }
      if (matches.length > 1) {
        throw _ToolProblem(
          'More than one file is named $raw. Choose the full path.',
          choices: matches.toList(),
        );
      }
      if (matches.length == 1) return matches.single;
      throw _ToolProblem('No file named $raw was found in the library.');
    }
    return raw;
  }

  /// Parse a string-list tool parameter (`paragraphs`) from either a JSON
  /// array or a single string emitted by a quantized on-device model.
  static List<String> parseStringList(Object? raw) {
    if (raw is List) {
      return raw.map((e) => '$e').toList();
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return const [];
      final sep = trimmed.contains('\n\n') ? RegExp(r'\n{2,}') : RegExp(r'\n');
      return trimmed
          .split(sep)
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    return const [];
  }

  /// Parse `cells` for `sheet_edit` from either the canonical list of
  /// `{ref, value}` maps or a flattened `"A1=Item,B1=Cost,B4==SUM(B2:B3)"`
  /// string emitted by a quantized model.
  static List<({String ref, String value})> parseCellsArg(Object? raw) {
    final out = <({String ref, String value})>[];
    void addPair(String s) {
      final eq = s.indexOf('=');
      if (eq <= 0) return;
      final ref = s.substring(0, eq).trim();
      final val = s.substring(eq + 1).trim();
      if (parseA1(ref) != null) {
        out.add((ref: ref.toUpperCase(), value: val));
      }
    }

    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final ref = (_str(item['ref']) ?? '').trim();
          final val = _str(item['value']) ?? '';
          if (parseA1(ref) != null) {
            out.add((ref: ref.toUpperCase(), value: val));
          }
        } else if (item is String) {
          addPair(item);
        }
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      final parts = raw.trim().split(RegExp(r'[,;\n]+\s*(?=[A-Za-z]+\d+\s*=)'));
      for (final part in parts) {
        addPair(part);
      }
    }
    return out;
  }

  static Future<String> _newDocPath(String name, String ext) async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/Edited');
    if (!await dir.exists()) await dir.create(recursive: true);
    var base = sanitizeFileName(name);
    if (base.isEmpty) {
      base = 'doc_${DateTime.now().millisecondsSinceEpoch}';
    }
    if (!base.toLowerCase().endsWith('.$ext')) {
      base = '$base.$ext';
    }
    var candidate = File('${dir.path}/$base');
    if (!await candidate.exists()) return candidate.path;
    final stem = base.substring(0, base.length - ext.length - 1);
    for (var n = 2; n < 1000; n++) {
      candidate = File('${dir.path}/$stem ($n).$ext');
      if (!await candidate.exists()) return candidate.path;
    }
    return '${dir.path}/${stem}_${DateTime.now().millisecondsSinceEpoch}.$ext';
  }

  /// Repeat a failed public write without running the edit a second time.
  static Future<Map<String, dynamic>> publishSavedFile(
    String path,
    String location,
  ) async {
    try {
      final message = await DocumentSaveService.afterSave(
        workingPath: path,
        location: location,
      );
      final needsCopy = await DocumentSaveService.needsPublicCopy(path);
      final copy = needsCopy
          ? await PublicPdfSaveService.latestCopy(path)
          : null;
      if (needsCopy && copy == null) {
        throw StateError('No public copy was confirmed.');
      }
      return {
        'ok': true,
        'local_saved': true,
        'message': message,
        'publication': needsCopy ? 'published' : 'not_required',
        if (copy != null) 'public_path': copy.path,
      };
    } catch (_) {
      return {
        'ok': false,
        'local_saved': true,
        'publication': 'failed',
        'error':
            'Saved locally. Public copy failed. Retry publication only, without repeating the edit.',
      };
    }
  }

  /// Parse an A1 cell coordinate (`A1`, `C12`, `AA5`) to 0-based `(row, col)`.
  static ({int row, int col})? parseA1(String ref) {
    final m = RegExp(r'^([A-Za-z]+)(\d+)$').firstMatch(ref.trim());
    if (m == null) return null;
    final letters = m.group(1)!.toUpperCase();
    final rowNum = int.tryParse(m.group(2)!);
    if (rowNum == null || rowNum < 1 || rowNum > 1048576) return null;
    var col = 0;
    for (final code in letters.codeUnits) {
      col = col * 26 + (code - 64);
      if (col > 16384) return null;
    }
    return (row: rowNum - 1, col: col - 1);
  }

  static (int, int)? _parseRange(String? spec, int total) {
    if (spec == null || spec.trim().isEmpty) return null;
    final match = RegExp(r'^(\d+)(?:\s*-\s*(\d+))?$').firstMatch(spec.trim());
    final first = int.tryParse(match?[1] ?? '');
    final last = int.tryParse(match?[2] ?? match?[1] ?? '');
    if (first == null ||
        last == null ||
        first < 1 ||
        last < first ||
        last > total) {
      throw _ToolProblem(
        'Choose a page or ascending range between 1 and $total.',
      );
    }
    return (first - 1, last - 1);
  }

  // --------------------------------------------------------------- list_files

  static Future<Map<String, dynamic>> _listFiles(
    Map<String, dynamic> args,
  ) async {
    final query = (_str(args['query']) ?? '').trim().toLowerCase();
    final kindFilter = (_str(args['kind']) ?? '').trim().toLowerCase();
    final limit = (_int(args['limit']) ?? 20).clamp(1, 50);

    var entries = LibraryService.lastResult ?? const <LibraryEntry>[];
    if (entries.isEmpty) {
      entries = await LibraryService.scan();
    }

    final filtered = <Map<String, dynamic>>[];
    for (final e in entries) {
      if (kindFilter.isNotEmpty && e.kind.name != kindFilter) continue;
      if (query.isNotEmpty && !e.name.toLowerCase().contains(query)) continue;
      filtered.add({
        'path': e.path,
        'name': e.name,
        'kind': e.kind.name,
        'size_bytes': e.sizeBytes,
      });
      if (filtered.length >= limit) break;
    }
    return {'ok': true, 'count': filtered.length, 'files': filtered};
  }

  // ------------------------------------------------------------ read_document

  static Future<Map<String, dynamic>> _readDocument(
    Map<String, dynamic> args, {
    String? activeDocumentPath,
    String activePassword = '',
    AiExport? activePdf,
  }) async {
    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null) {
      return const {'ok': false, 'error': 'Missing required parameter: path'};
    }
    if (!await File(path).exists()) {
      return {'ok': false, 'error': 'File not found: $path'};
    }
    final maxChars = (_int(args['max_chars']) ?? 4000).clamp(400, 8000);
    final pageRange = _str(args['page_range']);
    final page = _ReadPage(args['cursor'], maxChars);
    final sheetName = _str(args['sheet_name']);
    final kind = DocKind.ofPath(path);

    switch (kind) {
      case DocKind.pdf:
        if (!PdfCoreService.isAvailable) {
          return const {
            'ok': false,
            'error': 'Native PDF engine is unavailable.',
          };
        }
        final export = path == activeDocumentPath && activePdf != null
            ? activePdf
            : await PdfCoreService.exportForAi(path, password: activePassword);
        final range = export.pageCount > 0
            ? _parseRange(pageRange, export.pageCount)
            : null;
        final buf = StringBuffer();
        final start = range?.$1 ?? 0;
        final last = range?.$2 ?? export.pageCount - 1;
        for (var i = start + page.start; i <= last; i++) {
          final piece = '[p. ${i + 1}] ${export.pages[i]}\n\n';
          buf.write(page.take(piece, i - start));
          if (page.full) break;
        }
        return {
          'ok': true,
          'path': path,
          'kind': 'pdf',
          'title': export.title,
          'page_count': export.pageCount,
          'has_text_layer': export.hasTextLayer,
          ...page.status,
          'text': buf.toString().trim(),
        };

      case DocKind.word:
        if (!WordCore.isAvailable) {
          return const {
            'ok': false,
            'error': 'Native Word engine is unavailable.',
          };
        }
        final doc = await WordCore.open(path);
        try {
          final info = doc.info();
          final counts = await doc.countsAsync();
          final blocks = await doc.blockSummariesAsync(page.start, 120);
          final paras = <Map<String, dynamic>>[];
          var tablesOmitted = false;
          for (final (i, block) in blocks.indexed) {
            if (block is TableBlock) tablesOmitted = true;
            final text = switch (block) {
              ParaBlock() => _paraText(block),
              OtherBlock() => block.text,
              TableBlock() => '[Table id=${block.id}, ${block.rowCount} rows]',
            };
            paras.add({
              'id': block.id,
              if (block is ParaBlock) 'style': block.style.styleName,
              if (block is TableBlock) 'type': 'table',
              'text': page.take(text, page.start + i),
            });
            if (page.full) break;
          }
          final next = page.start + paras.length;
          if (!page.full && next < info.blockCount && paras.isNotEmpty) {
            page.more(next);
          }
          return {
            'ok': true,
            'path': path,
            'kind': 'word',
            'format': info.format,
            'words': counts.words,
            'paragraph_count': counts.paragraphs,
            'block_count': info.blockCount,
            'first_block': page.start,
            ...page.status,
            if (tablesOmitted) 'truncated': true,
            if (tablesOmitted) 'tables_preview_only': true,
            'paragraphs': paras,
          };
        } finally {
          doc.close();
        }

      case DocKind.sheet:
        if (!SheetCore.isAvailable) {
          return const {
            'ok': false,
            'error': 'Native Sheet engine is unavailable.',
          };
        }
        final book = await SheetCore.open(path);
        try {
          final info = book.info();
          var sheetIdx = info.active;
          if (sheetName != null && sheetName.isNotEmpty) {
            final found = info.sheets.indexWhere(
              (s) => s.name.toLowerCase() == sheetName.toLowerCase(),
            );
            if (found < 0) {
              throw _ToolProblem(
                'Worksheet does not exist.',
                choices: info.sheets.map((s) => s.name).toList(),
              );
            }
            sheetIdx = found;
          }
          final sheet = info.sheets[sheetIdx];
          final used = sheet.used;
          final rowsOut = <List<String>>[];
          String? window;
          if (used != null) {
            const height = 81;
            const width = 21;
            final across = (used.c1 - used.c0) ~/ width + 1;
            final r0 = used.r0 + (page.start ~/ across) * height;
            final c0 = used.c0 + (page.start % across) * width;
            if (r0 > used.r1) {
              throw const _ToolProblem('Invalid worksheet cursor.');
            }
            final r1 = used.r1.clamp(r0, r0 + height - 1);
            final c1 = used.c1.clamp(c0, c0 + width - 1);
            window = '${cellName(r0, c0)}:${cellName(r1, c1)}';
            final win = book.window(sheetIdx, r0, c0, r1, c1);
            final byRow = <int, List<String>>{};
            for (final (i, cell) in win.cells.indexed.skip(page.item)) {
              final value = '${cellName(cell.row, cell.col)}: ${cell.text}';
              (byRow[cell.row] ??= []).add(
                page.take(value, page.start, item: i),
              );
              if (page.full) break;
            }
            rowsOut.addAll(byRow.values);
            if (!page.full && (r1 < used.r1 || c1 < used.c1)) {
              page.more(page.start + 1);
            }
          }
          return {
            'ok': true,
            'path': path,
            'kind': 'sheet',
            'format': info.format?.code ?? 'xlsx',
            'sheets': [for (final s in info.sheets) s.name],
            'active_sheet': sheet.name,
            'used_range': used?.toString() ?? 'empty',
            ...page.status,
            'window': window,
            'rows': rowsOut,
          };
        } finally {
          book.close();
        }

      case DocKind.slides:
        if (!SlideCore.isAvailable) {
          return const {
            'ok': false,
            'error': 'Native Slide engine is unavailable.',
          };
        }
        final deck = await SlideCore.open(path);
        try {
          final info = await deck.infoAsync();
          final range = info.slideCount > 0
              ? (_parseRange(pageRange, info.slideCount) ??
                    (0, info.slideCount - 1))
              : null;
          final slidesOut = <Map<String, dynamic>>[];
          if (range != null) {
            for (var i = range.$1 + page.start; i <= range.$2; i++) {
              final scene = await deck.sceneAsync(i);
              final notes = await deck.notesAsync(i);
              final shapes = <Map<String, dynamic>>[];
              final slide = i - range.$1;
              final first = slide == page.start ? page.item : 0;
              for (final (j, item) in scene.items.indexed.skip(first)) {
                final box = item.text;
                if (box == null) continue;
                final text = box.paras
                    .map((p) => p.runs.map((r) => r.text).join())
                    .join('\n')
                    .trim();
                if (text.isEmpty) continue;
                shapes.add({
                  'id': item.id,
                  'text': page.take(text, slide, item: j),
                });
                if (page.full) break;
              }
              slidesOut.add({
                'index': i,
                'shapes': shapes,
                if (!page.full && notes.trim().isNotEmpty)
                  'notes': page.take(notes, slide, item: scene.items.length),
              });
              if (page.full) break;
            }
          }
          return {
            'ok': true,
            'path': path,
            'kind': 'slides',
            'format': info.format,
            'slide_count': info.slideCount,
            ...page.status,
            'slides': slidesOut,
          };
        } finally {
          deck.close();
        }

      case DocKind.text:
        if (!TextCore.isAvailable) {
          final raw = await File(path).readAsString();
          final piece = page.take(raw, 0);
          return {
            'ok': true,
            'path': path,
            'kind': 'text',
            ...page.status,
            'text': piece,
          };
        }
        final doc = await TextCore.open(path);
        try {
          final info = await doc.infoAsync(withStats: true);
          final text = await doc.textAsync();
          final piece = page.take(text, 0);
          return {
            'ok': true,
            'path': path,
            'kind': 'text',
            'encoding': info.encoding,
            'line_ending': info.lineEnding.code,
            'lines': info.lines,
            'words': info.words,
            ...page.status,
            'text': piece,
          };
        } finally {
          doc.close();
        }

      case DocKind.archive:
        if (!ArchiveCore.isAvailable) {
          return const {
            'ok': false,
            'error': 'Native Archive engine is unavailable.',
          };
        }
        final listing = await ArchiveCore.listAsync(path);
        return {
          'ok': true,
          'path': path,
          'kind': 'archive',
          'format': listing.format.code,
          'entry_count': listing.entries.length,
          'truncated': page.start + 60 < listing.entries.length,
          if (page.start + 60 < listing.entries.length)
            'next_cursor': '${page.start + 60}:0:0',
          'entries': [
            for (final e in listing.entries.skip(page.start).take(60))
              {
                'index': e.index,
                'path': e.path,
                'size': e.size,
                'kind': e.kind.code,
              },
          ],
        };

      default:
        return {
          'ok': false,
          'error': 'Unsupported document format for reading: ${kind.label}',
        };
    }
  }

  // ---------------------------------------------------------- search_document

  static Future<Map<String, dynamic>> _searchDocument(
    Map<String, dynamic> args, {
    String? activeDocumentPath,
    String activePassword = '',
    AiExport? activePdf,
  }) async {
    final path = await _resolvePathAsync(args, activeDocumentPath);
    final query = _str(args['query']) ?? '';
    final matchCase = _bool(args['match_case']);
    if (path == null || query.isEmpty) {
      return const {'ok': false, 'error': 'Both path and query are required.'};
    }
    if (!await File(path).exists()) {
      return {'ok': false, 'error': 'File not found: $path'};
    }
    final kind = DocKind.ofPath(path);
    switch (kind) {
      case DocKind.word:
        final doc = await WordCore.open(path);
        try {
          final matches = await doc.findAsync(query, matchCase: matchCase);
          return {
            'ok': true,
            'count': matches.length,
            'matches': [
              for (final m in matches.take(30))
                {'para_id': m.para, 'start': m.start, 'length': m.length},
            ],
          };
        } finally {
          doc.close();
        }
      case DocKind.sheet:
        final book = await SheetCore.open(path);
        try {
          final info = book.info();
          final matches = book.find(query, matchCase: matchCase, limit: 30);
          return {
            'ok': true,
            'count': matches.length,
            'matches': [
              for (final m in matches)
                {
                  'sheet': info.sheets[m.sheet].name,
                  'ref': cellName(m.row, m.col),
                },
            ],
          };
        } finally {
          book.close();
        }
      case DocKind.text:
        final doc = await TextCore.open(path);
        try {
          final matches = await doc.findAsync(
            query,
            matchCase: matchCase,
            limit: 30,
          );
          return {
            'ok': true,
            'count': matches.length,
            'matches': [
              for (final m in matches)
                {'line': m.line + 1, 'start': m.start, 'end': m.end},
            ],
          };
        } finally {
          doc.close();
        }
      case DocKind.pdf:
        final export = path == activeDocumentPath && activePdf != null
            ? activePdf
            : await PdfCoreService.exportForAi(path, password: activePassword);
        final needle = matchCase ? query : query.toLowerCase();
        final hits = <Map<String, dynamic>>[];
        for (final c in export.chunks) {
          final hay = matchCase ? c.text : c.text.toLowerCase();
          if (hay.contains(needle)) {
            hits.add({
              'citation': c.citation,
              'excerpt': c.text.length > 220
                  ? '${c.text.substring(0, 220)}…'
                  : c.text,
            });
            if (hits.length >= 15) break;
          }
        }
        return {'ok': true, 'count': hits.length, 'matches': hits};
      case DocKind.slides:
        final deck = await SlideCore.open(path);
        try {
          final info = await deck.infoAsync();
          final needle = matchCase ? query : query.toLowerCase();
          final hits = <Map<String, dynamic>>[];
          for (var i = 0; i < info.slideCount; i++) {
            final scene = await deck.sceneAsync(i);
            for (final item in scene.items) {
              final textBox = item.text;
              if (textBox == null || textBox.paras.isEmpty) continue;
              final text = textBox.paras
                  .map((p) => p.runs.map((r) => r.text).join())
                  .join(' ');
              final hay = matchCase ? text : text.toLowerCase();
              if (hay.contains(needle)) {
                hits.add({
                  'slide_index': i,
                  'shape_id': item.id,
                  'text': text.trim(),
                });
              }
            }
          }
          return {'ok': true, 'count': hits.length, 'matches': hits};
        } finally {
          deck.close();
        }
      default:
        return {
          'ok': false,
          'error': 'Search not supported for ${kind.label}.',
        };
    }
  }

  // ---------------------------------------------------------------- word_edit

  static Future<Map<String, dynamic>> _wordEdit(
    Map<String, dynamic> args, {
    required _EditRequest? request,
    String? activeDocumentPath,
  }) async {
    if (!WordCore.isAvailable) {
      return const {'ok': false, 'error': 'Native Word engine is unavailable.'};
    }
    final action = _str(args['action']) ?? '';

    if (action == 'create') {
      final outName = _str(args['output_name']) ?? 'document';
      final rawParas = parseStringList(args['paragraphs']);
      final doc = WordCore.create();
      try {
        final blocks = doc.blocks(0, 5);
        final firstId = blocks.whereType<ParaBlock>().firstOrNull?.id ?? 0;
        if (rawParas.isNotEmpty) {
          doc.setParagraphs(firstId, firstId, [
            for (var i = 0; i < rawParas.length; i++)
              NewParagraph([
                TextEdit(rawParas[i], const RunStyle()),
              ], style: i == 0 && rawParas.length > 1 ? 'Heading1' : null),
          ]);
        }
        final outPath = await _newDocPath(outName, 'docx');
        await doc.save(outPath);

        return {
          'ok': true,
          'action': 'create',
          'saved_path': outPath,
          'paragraphs': rawParas.length,
        };
      } finally {
        doc.close();
      }
    }

    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null || !await File(path).exists()) {
      return {'ok': false, 'error': 'Word file not found: $path'};
    }

    final doc = await WordCore.open(path);
    try {
      final info = doc.info();
      if (action == 'export_pdf') {
        final baseName =
            _str(args['output_name']) ??
            DocKind.titleOf(documentDisplayName(path));
        final outPath = await _newDocPath(baseName, 'pdf');
        final pages = await doc.exportPdf(
          outPath,
          fontDirs: exportFontDirs(),
          title: baseName,
        );

        return {
          'ok': true,
          'action': 'export_pdf',
          'saved_path': outPath,
          'pages': pages,
        };
      }

      late final String savePath;
      if (info.writesBack) {
        savePath = await DocumentSaveService.workingPathFor(path);
      } else {
        savePath = await _newDocPath(
          DocKind.titleOf(documentDisplayName(path)),
          'docx',
        );
      }

      switch (action) {
        case 'replace_all':
          final find = _str(args['find']) ?? '';
          final replace = _str(args['replace']) ?? '';
          final res = await doc.replaceAllAsync(
            find,
            replace,
            matchCase: _bool(args['match_case']),
          );
          await doc.save(
            await request!.approve(
              savePath,
              summary: 'Replace ${res.count} matches.',
            ),
          );

          return {
            'ok': true,
            'action': 'replace_all',
            'replacements': res.count,
            'saved_path': savePath,
          };

        case 'set_paragraph':
          final paraId = _int(args['para_id']);
          final text = _str(args['text']) ?? '';
          if (paraId == null) {
            return const {'ok': false, 'error': 'para_id is required.'};
          }
          final existing = doc.paragraph(paraId);
          if (existing == null) {
            throw const _ToolProblem('Paragraph not found.');
          }
          final style = _str(args['style']) ?? existing.style.styleId;
          final runStyle = existing.style.mark;
          doc.setParagraphs(paraId, paraId, [
            NewParagraph([TextEdit(text, runStyle)], style: style),
          ]);
          await doc.save(await request!.approve(savePath));

          return {
            'ok': true,
            'action': 'set_paragraph',
            'para_id': paraId,
            'saved_path': savePath,
          };

        case 'append_paragraph':
          final text = _str(args['text']) ?? '';
          final style = _str(args['style']);
          final inserted = doc.appendParagraph(
            NewParagraph([TextEdit(text, const RunStyle())], style: style),
          );
          await doc.save(await request!.approve(savePath));

          return {
            'ok': true,
            'action': 'append_paragraph',
            'para_id': inserted.ids.single,
            'saved_path': savePath,
          };

        case 'delete_block':
          final id = _int(args['para_id']);
          if (id == null) {
            return const {'ok': false, 'error': 'para_id is required.'};
          }
          final paragraph = doc.paragraph(id);
          doc.deleteBlock(id);
          await doc.save(
            await request!.approve(
              savePath,
              summary: paragraph == null
                  ? 'Delete block $id.'
                  : 'Delete paragraph: ${paragraph.text}',
            ),
          );

          return {
            'ok': true,
            'action': 'delete_block',
            'deleted_id': id,
            'saved_path': savePath,
          };

        case 'insert_table':
          final afterId = _int(args['para_id']) ?? 0;
          final rows = (_int(args['rows']) ?? 2).clamp(1, 50);
          final cols = (_int(args['cols']) ?? 2).clamp(1, 20);
          doc.insertTable(afterId, rows, cols);
          await doc.save(await request!.approve(savePath));

          return {
            'ok': true,
            'action': 'insert_table',
            'rows': rows,
            'cols': cols,
            'saved_path': savePath,
          };

        default:
          return {'ok': false, 'error': 'Unknown word_edit action: $action'};
      }
    } finally {
      doc.close();
    }
  }

  // --------------------------------------------------------------- sheet_edit

  static Future<Map<String, dynamic>> _sheetEdit(
    Map<String, dynamic> args, {
    required _EditRequest? request,
    String? activeDocumentPath,
  }) async {
    if (!SheetCore.isAvailable) {
      return const {
        'ok': false,
        'error': 'Native Sheet engine is unavailable.',
      };
    }
    final action = _str(args['action']) ?? '';

    if (action == 'create') {
      final outName = _str(args['output_name']) ?? 'spreadsheet';
      final sheetName = _str(args['name']);
      final cells = parseCellsArg(args['cells']);
      final book = SheetCore.create();
      try {
        if (sheetName != null && sheetName.trim().isNotEmpty) {
          book.apply({
            'op': 'renameSheet',
            'sheet': 0,
            'name': sheetName.trim(),
          });
        }
        final computed = <String, String>{};
        for (final entry in cells) {
          final rc = parseA1(entry.ref);
          if (rc == null) continue;
          book.setCell(0, rc.row, rc.col, entry.value);
        }
        await book.recalculateAsync();
        for (final entry in cells) {
          final rc = parseA1(entry.ref);
          if (rc == null) continue;
          final win = book.window(0, rc.row, rc.col, rc.row, rc.col);
          if (win.cells.isNotEmpty) {
            computed[entry.ref] = win.cells.first.text;
          }
        }
        final outPath = await _newDocPath(outName, 'xlsx');
        final warnings = await book.save(outPath, SheetFormat.xlsx);

        return {
          'ok': true,
          'action': 'create',
          'saved_path': outPath,
          'computed': computed,
          if (warnings.isNotEmpty) 'warnings': warnings,
        };
      } finally {
        book.close();
      }
    }

    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null || !await File(path).exists()) {
      return {'ok': false, 'error': 'Spreadsheet not found: $path'};
    }

    final book = await SheetCore.open(path);
    try {
      final info = book.info();
      if (info.sheets.length > 1 &&
          !args.containsKey('sheet_index') &&
          !const {'add_sheet', 'export_pdf'}.contains(action)) {
        throw const _ToolProblem('Choose a sheet_index for this workbook.');
      }
      final sheetIndex = _int(args['sheet_index']) ?? info.active;
      if (sheetIndex < 0 || sheetIndex >= info.sheets.length) {
        throw const _ToolProblem('The selected sheet does not exist.');
      }

      if (action == 'export_pdf') {
        final baseName =
            _str(args['output_name']) ??
            DocKind.titleOf(documentDisplayName(path));
        final outPath = await _newDocPath(baseName, 'pdf');
        final pages = await book.exportPdf(
          outPath,
          fontDirs: exportFontDirs(),
          title: baseName,
        );

        return {
          'ok': true,
          'action': 'export_pdf',
          'saved_path': outPath,
          'pages': pages,
        };
      }

      final delimited = const {
        SheetFormat.csv,
        SheetFormat.tsv,
      }.contains(info.saveFormat);
      final convert =
          delimited &&
          (args['as_xlsx'] == true ||
              const {'add_sheet', 'rename_sheet'}.contains(action));
      final saveFormat = convert ? SheetFormat.xlsx : info.saveFormat;
      final savePath = info.writesBack && !convert
          ? await DocumentSaveService.workingPathFor(path)
          : await _newDocPath(
              DocKind.titleOf(documentDisplayName(path)),
              saveFormat.code,
            );

      Future<Map<String, dynamic>> save() async {
        final target = await request!.approve(
          savePath,
          summary:
              'Sheet: ${info.sheets[sheetIndex].name} · Save as ${saveFormat.code}',
        );
        final warnings = await book.save(target, saveFormat);
        return {
          'saved_path': target,
          'format': saveFormat.code,
          if (warnings.isNotEmpty) 'warnings': warnings,
        };
      }

      switch (action) {
        case 'set_cells':
          final cells = parseCellsArg(args['cells']);
          final computed = <String, String>{};
          var updated = 0;
          for (final entry in cells) {
            final rc = parseA1(entry.ref);
            if (rc == null) continue;
            book.setCell(sheetIndex, rc.row, rc.col, entry.value);
            updated++;
          }
          await book.recalculateAsync();
          for (final entry in cells) {
            final rc = parseA1(entry.ref);
            if (rc == null) continue;
            final win = book.window(sheetIndex, rc.row, rc.col, rc.row, rc.col);
            if (win.cells.isNotEmpty) {
              computed[entry.ref] = win.cells.first.text;
            }
          }
          return {
            'ok': true,
            'action': 'set_cells',
            'updated': updated,
            'computed': computed,
            ...await save(),
          };

        case 'insert_rows':
        case 'delete_rows':
        case 'insert_cols':
        case 'delete_cols':
          final opName = switch (action) {
            'insert_rows' => 'insertRows',
            'delete_rows' => 'deleteRows',
            'insert_cols' => 'insertCols',
            _ => 'deleteCols',
          };
          final at = args['at'] as int;
          final count = args['count'] as int;
          await book.applyAsync({
            'op': opName,
            'sheet': sheetIndex,
            'at': at,
            'count': count,
          });
          return {'ok': true, 'action': action, ...await save()};

        case 'add_sheet':
          final name = (_str(args['name']) ?? 'Sheet').trim();
          await book.applyAsync({'op': 'addSheet', 'name': name});
          return {
            'ok': true,
            'action': 'add_sheet',
            'name': name,
            ...await save(),
          };

        case 'rename_sheet':
          final name = (_str(args['name']) ?? '').trim();
          if (name.isEmpty) {
            return const {'ok': false, 'error': 'New sheet name is required.'};
          }
          await book.applyAsync({
            'op': 'renameSheet',
            'sheet': sheetIndex,
            'name': name,
          });
          return {
            'ok': true,
            'action': 'rename_sheet',
            'name': name,
            ...await save(),
          };

        default:
          return {'ok': false, 'error': 'Unknown sheet_edit action: $action'};
      }
    } finally {
      book.close();
    }
  }

  // --------------------------------------------------------------- slide_edit

  static Future<Map<String, dynamic>> _slideEdit(
    Map<String, dynamic> args, {
    required _EditRequest? request,
    String? activeDocumentPath,
  }) async {
    if (!SlideCore.isAvailable) {
      return const {
        'ok': false,
        'error': 'Native Slide engine is unavailable.',
      };
    }
    final action = _str(args['action']) ?? '';

    if (action == 'create') {
      final outName = _str(args['output_name']) ?? 'presentation';
      final slides = (args['slides'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      final deck = SlideCore.create();
      try {
        for (var i = 0; i < slides.length; i++) {
          if (i > 0) deck.addSlide(after: i - 1);
          final title = _str(slides[i]['title']) ?? '';
          final body = _str(slides[i]['body']) ?? '';
          final notes = _str(slides[i]['notes']) ?? '';
          final scene = deck.scene(i);
          final textShapes = scene.items.where((it) => it.editable).toList();
          if (title.isNotEmpty) {
            if (textShapes.isNotEmpty) {
              deck.setText(i, textShapes[0].id, title.split('\n'));
            } else {
              deck.addTextBox(i, 48, 48, 620, 72, title);
            }
          }
          if (body.isNotEmpty) {
            if (textShapes.length > 1) {
              deck.setText(i, textShapes[1].id, body.split('\n'));
            } else {
              deck.addTextBox(i, 48, 140, 620, 220, body);
            }
          }
          if (notes.isNotEmpty) {
            deck.setNotes(i, notes);
          }
        }
        final outPath = await _newDocPath(outName, 'pptx');
        await deck.save(outPath);

        return {
          'ok': true,
          'action': 'create',
          'saved_path': outPath,
          'slide_count': deck.info().slideCount,
        };
      } finally {
        deck.close();
      }
    }

    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null || !await File(path).exists()) {
      return {'ok': false, 'error': 'Presentation not found: $path'};
    }

    final deck = await SlideCore.open(path);
    try {
      final info = await deck.infoAsync();
      for (final key in ['slide_index', 'to_index']) {
        if (args[key] is int && args[key] >= info.slideCount) {
          throw const _ToolProblem('The selected slide does not exist.');
        }
      }
      if (action == 'export_pdf') {
        final baseName =
            _str(args['output_name']) ??
            DocKind.titleOf(documentDisplayName(path));
        final outPath = await _newDocPath(baseName, 'pdf');
        final pages = await deck.exportPdf(
          outPath,
          fontDirs: exportFontDirs(),
          title: baseName,
        );

        return {
          'ok': true,
          'action': 'export_pdf',
          'saved_path': outPath,
          'pages': pages,
        };
      }

      final savePath = info.writesBack
          ? await DocumentSaveService.workingPathFor(path)
          : await _newDocPath(
              DocKind.titleOf(documentDisplayName(path)),
              'pptx',
            );

      switch (action) {
        case 'set_shape_text':
          final slideIndex = _int(args['slide_index']) ?? 0;
          final shapeId = _int(args['shape_id']);
          if (shapeId == null) {
            return const {'ok': false, 'error': 'shape_id is required.'};
          }
          final paras = parseStringList(args['paragraphs']);
          deck.setText(slideIndex, shapeId, paras);
          await deck.save(await request!.approve(savePath));

          return {'ok': true, 'action': action, 'saved_path': savePath};

        case 'add_text_box':
          final slideIndex = _int(args['slide_index']) ?? 0;
          final text = _str(args['text']) ?? '';
          deck.addTextBox(slideIndex, 60, 120, 560, 140, text);
          await deck.save(await request!.approve(savePath));

          return {'ok': true, 'action': action, 'saved_path': savePath};

        case 'add_slide':
          final after = _int(args['slide_index']);
          final res = deck.addSlide(after: after);
          final idx = res.slide ?? (deck.info().slideCount - 1);
          final title = _str(args['title']) ?? '';
          final body = _str(args['text']) ?? '';
          final scene = deck.scene(idx);
          final textShapes = scene.items.where((it) => it.editable).toList();
          if (title.isNotEmpty) {
            if (textShapes.isNotEmpty) {
              deck.setText(idx, textShapes[0].id, title.split('\n'));
            } else {
              deck.addTextBox(idx, 48, 48, 620, 72, title);
            }
          }
          if (body.isNotEmpty) {
            if (textShapes.length > 1) {
              deck.setText(idx, textShapes[1].id, body.split('\n'));
            } else {
              deck.addTextBox(idx, 48, 140, 620, 220, body);
            }
          }
          await deck.save(await request!.approve(savePath));

          return {
            'ok': true,
            'action': 'add_slide',
            'slide_index': idx,
            'saved_path': savePath,
          };

        case 'delete_slide':
          final slideIndex = _int(args['slide_index']) ?? 0;
          deck.deleteSlide(slideIndex);
          await deck.save(await request!.approve(savePath));

          return {'ok': true, 'action': action, 'saved_path': savePath};

        case 'move_slide':
          final from = _int(args['slide_index']) ?? 0;
          final to = _int(args['to_index']) ?? 0;
          deck.moveSlide(from, to);
          await deck.save(await request!.approve(savePath));

          return {'ok': true, 'action': action, 'saved_path': savePath};

        case 'set_notes':
          final slideIndex = _int(args['slide_index']) ?? 0;
          final notes = _str(args['text']) ?? '';
          deck.setNotes(slideIndex, notes);
          await deck.save(await request!.approve(savePath));

          return {'ok': true, 'action': action, 'saved_path': savePath};

        default:
          return {'ok': false, 'error': 'Unknown slide_edit action: $action'};
      }
    } finally {
      deck.close();
    }
  }

  // ---------------------------------------------------------------- text_edit

  static Future<Map<String, dynamic>> _textEdit(
    Map<String, dynamic> args, {
    required _EditRequest? request,
    String? activeDocumentPath,
  }) async {
    if (!TextCore.isAvailable) {
      return const {'ok': false, 'error': 'Native Text engine is unavailable.'};
    }
    final action = _str(args['action']) ?? '';

    if (action == 'create') {
      final rawName = (_str(args['output_name']) ?? 'note.txt').trim();
      final ext = DocKind.extensionOf(rawName);
      if (ext.isNotEmpty &&
          DocKind.ofPath(rawName) != DocKind.text &&
          !const {'csv', 'tsv'}.contains(ext)) {
        throw const _ToolProblem('Choose a text filename such as note.txt.');
      }
      final stem = ext.isEmpty
          ? rawName
          : rawName.substring(0, rawName.length - ext.length - 1);
      final outPath = await _newDocPath(stem, ext.isEmpty ? 'txt' : ext);
      final doc = TextCore.create();
      try {
        await doc.setTextAsync(_str(args['text']) ?? '');
        await doc.save(outPath);

        return {'ok': true, 'action': 'create', 'saved_path': outPath};
      } finally {
        doc.close();
      }
    }

    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null || !await File(path).exists()) {
      return {'ok': false, 'error': 'Text file not found: $path'};
    }

    final doc = await TextCore.open(path);
    try {
      if ((await doc.infoAsync()).decodeErrors != 0) {
        throw const _ToolProblem(
          'Choose the original encoding in the text editor to avoid losing unreadable bytes.',
        );
      }
      Future<String> save() async {
        final info = await doc.infoAsync(withStats: true);
        final convert = (info.unmappable ?? 0) != 0;
        if (convert) await doc.setFormatAsync(encoding: 'UTF-8');
        final target = convert
            ? await _newDocPath(
                DocKind.titleOf(documentDisplayName(path)),
                DocKind.extensionOf(path),
              )
            : await DocumentSaveService.workingPathFor(path);
        final destination = await request!.approve(
          target,
          summary: convert
              ? 'These characters need a separate UTF-8 copy. The original will be kept.'
              : null,
        );
        await doc.save(destination);
        return destination;
      }

      switch (action) {
        case 'replace_all':
          final count = await doc.replaceAllAsync(
            _str(args['find']) ?? '',
            _str(args['replace']) ?? '',
            matchCase: _bool(args['match_case']),
          );
          return {
            'ok': true,
            'action': 'replace_all',
            'replacements': count,
            'saved_path': await save(),
          };

        case 'set_text':
          await doc.setTextAsync(_str(args['text']) ?? '');
          return {'ok': true, 'action': 'set_text', 'saved_path': await save()};

        case 'append':
          final current = await doc.textAsync();
          await doc.setTextAsync('$current${_str(args['text']) ?? ''}');
          return {'ok': true, 'action': 'append', 'saved_path': await save()};

        case 'format_json':
          final current = await doc.textAsync();
          final indent = (_int(args['indent']) ?? 2).clamp(0, 8);
          final formatted = await TextCore.formatJsonAsync(
            current,
            indent: indent,
          );
          await doc.setTextAsync(formatted);
          return {
            'ok': true,
            'action': 'format_json',
            'saved_path': await save(),
          };

        default:
          return {'ok': false, 'error': 'Unknown text_edit action: $action'};
      }
    } finally {
      doc.close();
    }
  }

  // ----------------------------------------------------------------- pdf_edit

  static Future<Map<String, dynamic>> _pdfEdit(
    Map<String, dynamic> args, {
    String? activeDocumentPath,
    String activePassword = '',
  }) async {
    if (!PdfCoreService.isAvailable) {
      return const {'ok': false, 'error': 'Native PDF engine is unavailable.'};
    }
    final action = _str(args['action']) ?? '';
    final outName = _str(args['output_name']);

    if (action == 'merge') {
      final paths = (args['paths'] as List? ?? const [])
          .map((e) => '$e')
          .where((p) => p.isNotEmpty)
          .toList();
      if (paths.length < 2) {
        return const {
          'ok': false,
          'error': 'At least two PDF paths are required to merge.',
        };
      }
      final saved = await PdfCoreService.merge(paths, fileName: outName);

      return {'ok': true, 'action': 'merge', 'saved_path': saved};
    }

    final path = await _resolvePathAsync(args, activeDocumentPath);
    if (path == null || !await File(path).exists()) {
      return {'ok': false, 'error': 'PDF file not found: $path'};
    }

    switch (action) {
      case 'extract_pages':
        final pages = _str(args['pages']) ?? '';
        final saved = await PdfCoreService.extractPages(
          path,
          pages,
          password: activePassword,
          fileName: outName,
        );

        return {'ok': true, 'action': 'extract_pages', 'saved_path': saved};

      case 'delete_pages':
        final pages = _str(args['pages']) ?? '';
        final saved = await PdfCoreService.deletePages(
          path,
          pages,
          password: activePassword,
        );

        return {'ok': true, 'action': 'delete_pages', 'saved_path': saved};

      case 'rotate_pages':
        final degrees = _int(args['degrees']) ?? 90;
        final pages = _str(args['pages']) ?? '';
        final saved = await PdfCoreService.rotatePages(
          path,
          degrees,
          pages: pages,
          password: activePassword,
        );

        return {'ok': true, 'action': 'rotate_pages', 'saved_path': saved};

      case 'reorder_pages':
        final order = _str(args['order']) ?? '';
        final saved = await PdfCoreService.reorderPages(
          path,
          order,
          password: activePassword,
        );

        return {'ok': true, 'action': 'reorder_pages', 'saved_path': saved};

      case 'compress':
        final level = switch (_str(args['level'])) {
          'light' => PdfCompressLevel.light,
          'strong' => PdfCompressLevel.strong,
          _ => PdfCompressLevel.recommended,
        };
        final (saved, report) = await PdfCoreService.compress(
          path,
          level,
          password: activePassword,
          fileName: outName,
        );

        return {
          'ok': true,
          'action': 'compress',
          'original_bytes': report.bytesBefore,
          'compressed_bytes': report.bytesAfter,
          'saved_path': saved,
        };

      case 'set_metadata':
        final saved = await PdfCoreService.setMetadata(
          path,
          PdfMetadata(
            title: _str(args['title']),
            author: _str(args['author']),
            subject: _str(args['subject']),
          ),
          password: activePassword,
        );

        return {'ok': true, 'action': 'set_metadata', 'saved_path': saved};

      case 'protect':
        final pw = _str(args['user_password']) ?? '';
        if (pw.isEmpty) {
          return const {'ok': false, 'error': 'user_password is required.'};
        }
        final saved = await PdfCoreService.protect(
          path,
          pw,
          password: activePassword,
          fileName: outName,
        );

        return {'ok': true, 'action': 'protect', 'saved_path': saved};

      default:
        return {'ok': false, 'error': 'Unknown pdf_edit action: $action'};
    }
  }

  // ------------------------------------------------------------- archive_edit

  static Future<Map<String, dynamic>> _archiveEdit(
    Map<String, dynamic> args, {
    String? activeDocumentPath,
  }) async {
    if (!ArchiveCore.isAvailable) {
      return const {
        'ok': false,
        'error': 'Native Archive engine is unavailable.',
      };
    }
    final action = _str(args['action']) ?? '';

    if (action == 'create_zip') {
      final paths = (args['paths'] as List? ?? const [])
          .map((e) => '$e')
          .where((p) => p.isNotEmpty)
          .toList();
      if (paths.isEmpty) {
        return const {
          'ok': false,
          'error': 'At least one source file path is required.',
        };
      }
      final outName = _str(args['output_name']) ?? 'archive';
      final outPath = await _newDocPath(outName, 'zip');
      final packed = await ArchiveCore.createAsync([
        for (final p in paths) ArchiveSource(p),
      ], outPath);

      return {
        'ok': true,
        'action': 'create_zip',
        'packed_count': packed,
        'saved_path': outPath,
      };
    }

    if (action == 'extract_all') {
      final path = await _resolvePathAsync(args, activeDocumentPath);
      if (path == null || !await File(path).exists()) {
        return {'ok': false, 'error': 'Archive not found: $path'};
      }
      final docs = await getApplicationDocumentsDirectory();
      final folderName = sanitizeFileName(
        _str(args['output_name']) ?? DocKind.titleOf(documentDisplayName(path)),
      );
      final outDir = Directory(
        '${docs.path}/Extracted/${folderName.isEmpty ? 'archive' : folderName}',
      );
      await outDir.create(recursive: true);
      final res = await ArchiveCore.extractAllAsync(path, outDir.path);
      return {
        'ok': res.written.isNotEmpty || res.skipped.isEmpty,
        if (res.skipped.isNotEmpty) ...{
          'partial': res.written.isNotEmpty,
          if (res.written.isEmpty) 'error': 'No files could be extracted.',
          'warnings': [for (final item in res.skipped.take(10)) item.reason],
        },
        'action': 'extract_all',
        'written_count': res.written.length,
        'skipped_count': res.skipped.length,
        'output_dir': outDir.path,
      };
    }

    return {'ok': false, 'error': 'Unknown archive_edit action: $action'};
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// A continuation points to a block or window, an item in it, and the
/// next UTF-16 offset. Never cut a surrogate pair at the character budget.
class _ReadPage {
  _ReadPage(Object? cursor, this.remaining) {
    if (cursor == null) return;
    final parts = cursor.toString().split(':').map(int.tryParse).toList();
    if (parts.length != 3 ||
        parts.any((v) => v == null || v < 0 || v > 0x7fffffff)) {
      throw const _ToolProblem('Invalid continuation cursor.');
    }
    start = parts[0]!;
    item = parts[1]!;
    offset = parts[2]!;
  }
  int remaining;
  int start = 0;
  int item = 0;
  int offset = 0;
  String? _next;
  bool get full => _next != null;
  Map<String, dynamic> get status => {
    'truncated': full,
    if (full) 'next_cursor': _next,
  };

  void more(int index) => _next = '$index:0:0';

  String take(String value, int index, {int item = 0}) {
    final begin = index == start && item == this.item ? offset : 0;
    if (begin > value.length) {
      throw const _ToolProblem('The document changed. Restart the read.');
    }
    var end = (begin + remaining).clamp(begin, value.length);
    if (end < value.length) {
      if (end > begin && (value.codeUnitAt(end - 1) & 0xfc00) == 0xd800) end--;
      _next = '$index:$item:$end';
    }
    remaining -= end - begin;
    return value.substring(begin, end);
  }
}
