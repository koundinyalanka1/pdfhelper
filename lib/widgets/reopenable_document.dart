import 'package:flutter/widgets.dart';

/// Lets a document screen open its file again from scratch, in place: after
/// the AI has changed the file on disk, so the screen shows the AI's edits
/// and a later save cannot quietly undo them.
///
/// The screen below is built anew, so its own code closes the old session
/// and opens the file, as on first opening it. The route stays the same,
/// and so does whoever waits for it to close: the Files tab waits for a new
/// note's editor, then deletes the note if it was left empty.
class ReopenableDocument extends StatefulWidget {
  const ReopenableDocument({
    super.key,
    required this.path,
    required this.builder,
  });

  /// The file first opened.
  final String path;

  /// The screen for [path]. [reopened] is true once the file has been
  /// opened again; it exists by then, even if it started as a new document.
  final Widget Function(String path, bool reopened) builder;

  /// Opens the document [context] is in again, at [path]: a save can move a
  /// file (a Word 97 document is saved as a new .docx). False when the
  /// screen is not under a [ReopenableDocument], so it cannot be.
  static bool reopen(BuildContext context, String path) {
    final state = context.findAncestorStateOfType<_ReopenableDocumentState>();
    if (state == null) return false;
    state._reopen(path);
    return true;
  }

  @override
  State<ReopenableDocument> createState() => _ReopenableDocumentState();
}

class _ReopenableDocumentState extends State<ReopenableDocument> {
  late String _path = widget.path;
  var _openings = 0;

  void _reopen(String path) {
    setState(() {
      _path = path;
      _openings++;
    });
  }

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey(_openings),
    child: widget.builder(_path, _openings > 0),
  );
}
