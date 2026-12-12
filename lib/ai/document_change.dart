part of 'doc_tools.dart';

/// An existing document may only be changed after reviewing this request.
/// The model never supplies the approval or the source revision.
typedef ConfirmDocumentChange = Future<bool> Function(DocumentChange change);

class DocumentChange {
  const DocumentChange(this.path, this.destination, this.action, this.details);

  final String path;
  final String destination;
  final String action;
  final String details;

  bool get createsCopy => path != destination;
}

class _ToolProblem implements Exception {
  const _ToolProblem(this.message, {this.choices});
  final String message;
  final List<String>? choices;
}

class _EditRequest {
  _EditRequest(
    this.path,
    this.revision,
    this.args,
    this.confirm,
    this.isCurrent,
  );

  final String path;
  final String revision;
  final Map<String, dynamic> args;
  final ConfirmDocumentChange? confirm;
  final bool Function()? isCurrent;

  Future<String> approve(String target, {String? summary}) async {
    final callback = confirm;
    if (callback == null || isCurrent?.call() == false) {
      throw const _ToolProblem(
        'Editing requires confirmation in the active chat.',
      );
    }
    final details = <String>[
      ?summary,
      for (final entry in args.entries)
        if (!const {'path', 'action', 'user_password'}.contains(entry.key))
          '${entry.key.replaceAll('_', ' ')} = ${jsonEncode(entry.value)}',
    ];
    final change = DocumentChange(
      path,
      target,
      args['action'] as String,
      details.join('\n'),
    );
    if (!await callback(change)) {
      throw const _ToolProblem('Edit cancelled. No changes were saved.');
    }
    if (await Sha256Digest.hashFile(path) != revision ||
        (target != path && await File(target).exists()) ||
        isCurrent?.call() == false) {
      throw const _ToolProblem(
        'The file or chat changed. Read the document again before editing.',
      );
    }
    return target;
  }
}

void _validateEdit(String tool, Map<String, dynamic> args) {
  Never invalid(String key) =>
      throw _ToolProblem('Missing or invalid $key for ${args["action"]}.');

  void string(String key, {bool allowEmpty = false}) {
    final value = args[key];
    if (value is! String || (!allowEmpty && value.trim().isEmpty)) invalid(key);
  }

  void number(String key, int min, int max) {
    final value = args[key];
    if (value is! int || value < min || value > max) invalid(key);
  }

  string('action');
  for (final key in ['path', 'output_name', 'style', 'name']) {
    if (args.containsKey(key)) string(key);
  }
  if (args.containsKey('match_case') && args['match_case'] is! bool) {
    invalid('match_case');
  }
  final action = args['action'];
  if (action == 'replace_all') {
    string('find');
    string('replace', allowEmpty: true);
  }
  if (args.containsKey('paragraphs')) {
    final raw = args['paragraphs'];
    if (raw is! String && (raw is! List || raw.any((v) => v is! String))) {
      invalid('paragraphs');
    }
  }
  switch (tool) {
    case 'text_edit':
      if (const {'set_text', 'append', 'create'}.contains(action)) {
        string('text', allowEmpty: action != 'append');
      }
      if (args.containsKey('indent')) number('indent', 0, 8);
    case 'word_edit':
      if (const {
        'set_paragraph',
        'delete_block',
        'insert_table',
      }.contains(action)) {
        number('para_id', 1, 0xffffffff);
      }
      if (action == 'set_paragraph' || action == 'append_paragraph') {
        string('text', allowEmpty: action == 'set_paragraph');
      }
      if (action == 'insert_table') {
        number('rows', 1, 50);
        number('cols', 1, 20);
      }
    case 'sheet_edit':
      if (args.containsKey('as_xlsx') && args['as_xlsx'] is! bool) {
        invalid('as_xlsx');
      }
      if (args.containsKey('sheet_index')) number('sheet_index', 0, 0x7fffffff);
      if (action == 'rename_sheet' || action == 'add_sheet') string('name');
      if (const {
        'insert_rows',
        'delete_rows',
        'insert_cols',
        'delete_cols',
      }.contains(action)) {
        final max = (action as String).endsWith('rows') ? 1048576 : 16384;
        number('at', 0, max - 1);
        number('count', 1, 500);
        if (args['at'] + args['count'] > max) invalid('range');
      }
      if (action == 'set_cells' || args.containsKey('cells')) {
        final cells = args['cells'];
        if (cells is List) {
          if (cells.isEmpty ||
              cells.any(
                (v) =>
                    v is! Map ||
                    v['ref'] is! String ||
                    v['value'] is! String ||
                    DocHelperTools.parseA1(v['ref'] as String) == null,
              )) {
            invalid('cells');
          }
        } else if (cells is String) {
          // Keep legacy flattened input, but do not silently apply a partial batch.
          final pieces = cells.split(RegExp(r'[,;\n]+\s*(?=[^,;\n=\s]+\s*=)'));
          if (pieces.any(
                (p) =>
                    !p.contains('=') ||
                    DocHelperTools.parseA1(p.split('=').first) == null,
              ) ||
              DocHelperTools.parseCellsArg(cells).length != pieces.length) {
            invalid('cells');
          }
        } else {
          invalid('cells');
        }
      }
    case 'slide_edit':
      if (action != 'create' &&
          action != 'export_pdf' &&
          (action != 'add_slide' || args.containsKey('slide_index'))) {
        number('slide_index', 0, 0x7fffffff);
      }
      if (action == 'move_slide') number('to_index', 0, 0x7fffffff);
      if (action == 'set_shape_text') {
        number('shape_id', 1, 0xffffffff);
        if (!args.containsKey('paragraphs')) invalid('paragraphs');
      }
      if (action == 'add_text_box' || action == 'set_notes') {
        string('text', allowEmpty: action == 'set_notes');
      }
      if (action == 'create' && args.containsKey('slides')) {
        final slides = args['slides'];
        if (slides is! List ||
            slides.any((v) => v is! Map || v.values.any((x) => x is! String))) {
          invalid('slides');
        }
      }
    case 'pdf_edit':
      if (action == 'extract_pages' || action == 'delete_pages') {
        string('pages');
      }
      if (action == 'reorder_pages') string('order');
      if (action == 'rotate_pages' &&
          !const {90, 180, 270, -90}.contains(args['degrees'])) {
        invalid('degrees');
      }
      if (action == 'protect') string('user_password');
  }
  if (action == 'merge' || action == 'create_zip') {
    final paths = args['paths'];
    if (paths is! List || paths.any((v) => v is! String || v.trim().isEmpty)) {
      invalid('paths');
    }
  }
}
