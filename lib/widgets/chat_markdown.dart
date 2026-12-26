import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_text_core/flutter_text_core.dart';
import 'package:url_launcher/url_launcher.dart';

import 'markup_view.dart';

/// An AI answer drawn as formatted text.
///
/// Models answer in Markdown: `##` headings, `**bold**`, `*` and `1.` lists,
/// tables and code. The text engine's Markdown reader, the one behind the
/// text editor's preview, turns it into blocks, and they are drawn here to
/// fit a chat bubble. Unlike a Markdown page, a line break the model writes
/// is kept, so a letter's address lines stay on lines of their own. Without
/// the engine the answer shows as written.
class ChatMarkdown extends StatefulWidget {
  const ChatMarkdown(
    this.text, {
    super.key,
    required this.color,
    this.dark = false,
  });

  final String text;

  /// The text's colour on the bubble.
  final Color color;

  /// Whether the bubble is on the dark theme, for links, lines and code.
  final bool dark;

  static final bool _canRead = TextCore.isAvailable && TextCore.canReadMarkup;

  /// [markdown] read into blocks, or null without the text engine.
  static MarkupDocument? read(String markdown) {
    if (!_canRead) return null;
    try {
      return TextCore.markdown(keepLineBreaks(markdown));
    } on Object {
      return null;
    }
  }

  /// [markdown] as plain text, for copying into a message or an e-mail: no
  /// `#` or `**`, list items marked with bullets or numbers, and a table's
  /// cells separated by bars.
  static String plainText(String markdown) {
    final document = read(markdown);
    if (document == null) return markdown.trim();
    return _plain(document.blocks).trim();
  }

  /// [text] with each line break inside a paragraph marked as a hard one
  /// (two spaces before it), so the reader keeps the line rather than
  /// joining it to the next, as Markdown otherwise would. Code blocks,
  /// table rows and lines that begin a block of their own stay as they are.
  @visibleForTesting
  static String keepLineBreaks(String text) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    String? fence;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trimLeft();
      final marker = _fence.firstMatch(line)?.group(1);
      if (fence != null) {
        // A code block runs to a fence of the same mark, at least as long.
        if (marker != null &&
            marker[0] == fence[0] &&
            marker.length >= fence.length &&
            line.substring(marker.length).trim().isEmpty) {
          fence = null;
        }
        continue;
      }
      if (marker != null) {
        fence = marker;
        continue;
      }
      if (i + 1 >= lines.length) break;
      final next = lines[i + 1].trimLeft();
      if (line.isEmpty ||
          next.isEmpty ||
          line.contains('|') ||
          next.contains('|') ||
          _ownLine.hasMatch(line) ||
          _blockStart.hasMatch(next)) {
        continue;
      }
      lines[i] = '${lines[i].trimRight()}  ';
    }
    return lines.join('\n');
  }

  static final _fence = RegExp(r'^(`{3,}|~{3,})');

  /// A line that is a block by itself: a heading, a rule, or the underline
  /// of the heading above it.
  static final _ownLine = RegExp(
    r'^(#{1,6}(\s|$)|(\*\s*){3,}$|(-\s*){3,}$|(_\s*){3,}$|=+\s*$)',
  );

  /// The start of a line that begins a block instead of going on with the
  /// paragraph above it: a heading, list item, quote, code fence, rule or
  /// heading underline.
  static final _blockStart = RegExp(
    r'^(#{1,6}(\s|$)|[-*+](\s|$)|\d{1,9}[.)](\s|$)|>|`{3,}|~{3,}|'
    r'(\*\s*){3,}$|(-\s*){3,}$|(_\s*){3,}$|=+\s*$)',
  );

  static String _plain(List<MarkupBlock> blocks, {String gap = '\n\n'}) =>
      blocks.map(_plainBlock).where((text) => text.isNotEmpty).join(gap);

  static String _plainBlock(MarkupBlock block) => switch (block) {
    MarkupHeading(:final inlines) => _plainInlines(inlines),
    MarkupParagraph(:final inlines) => _plainInlines(inlines),
    MarkupQuote(:final blocks) => _plain(blocks),
    MarkupList() => [
      for (var i = 0; i < block.items.length; i++) _plainItem(block, i),
    ].join('\n'),
    MarkupCode(:final text) => text,
    MarkupRule() => '',
    MarkupTable() => [
      if (block.header.isNotEmpty) block.header.map(_plainInlines).join(' | '),
      for (final row in block.rows) row.map(_plainInlines).join(' | '),
    ].join('\n'),
  };

  static String _plainItem(MarkupList list, int index) {
    final item = list.items[index];
    final marker = switch (item.checked) {
      true => '☑',
      false => '☐',
      null => list.ordered ? '${list.start + index}.' : '•',
    };
    final body = _plain(item.blocks, gap: '\n');
    // Later lines of the item line up under its first.
    return '$marker ${body.replaceAll('\n', '\n${' ' * (marker.length + 1)}')}';
  }

  static String _plainInlines(List<MarkupInline> inlines) => [
    for (final inline in inlines)
      switch (inline) {
        MarkupText(:final text) => text,
        MarkupImage(:final alt) => alt,
        MarkupBreak() => '\n',
      },
  ].join();

  @override
  State<ChatMarkdown> createState() => _ChatMarkdownState();
}

class _ChatMarkdownState extends State<ChatMarkdown> {
  /// What [_built] was made from. The chat rebuilds every bubble for each
  /// word an answer streams in; an unchanged bubble keeps its widgets, and
  /// with them its links' tap recognizers, so a tap on one is not lost.
  (String, Color, bool)? _builtFrom;
  Widget? _built;
  var _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    _forget(_recognizers);
    super.dispose();
  }

  static void _forget(List<TapGestureRecognizer> recognizers) {
    for (final recognizer in recognizers) {
      recognizer.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final from = (widget.text, widget.color, widget.dark);
    final built = _built;
    if (built != null && from == _builtFrom) return built;

    final look = _Look(color: widget.color, dark: widget.dark);
    final document = ChatMarkdown.read(widget.text);
    final old = _recognizers;
    _recognizers = [];
    final Widget fresh = document == null
        ? Text(widget.text, style: look.body)
        : _Blocks(look, _recognizers).column(document.blocks, 0);
    _forget(old);
    _builtFrom = from;
    return _built = fresh;
  }
}

/// Colours and sizes for one bubble's text.
class _Look {
  const _Look({required this.color, required this.dark});

  final Color color;
  final bool dark;

  Color get muted => color.withValues(alpha: 0.75);

  Color get link => dark ? const Color(0xFF64B5F6) : const Color(0xFF0563C1);

  /// Table borders, rules and the bar beside quotes.
  Color get line => dark ? Colors.white24 : Colors.black26;

  /// Behind code blocks and table headers.
  Color get tint => dark ? const Color(0x1FFFFFFF) : const Color(0x0F000000);

  /// Behind inline code.
  Color get codeTint =>
      dark ? const Color(0x33656C76) : const Color(0x1F818B98);

  TextStyle get body => TextStyle(color: color, fontSize: 14, height: 1.45);

  TextStyle get note => TextStyle(color: muted, fontSize: 12);

  TextStyle get code => TextStyle(
    fontFamily: 'monospace',
    fontSize: 12.5,
    height: 1.4,
    color: color,
  );

  TextStyle cell(Color ink, {bool header = false}) => TextStyle(
    color: ink,
    fontSize: 13,
    height: 1.35,
    fontWeight: header ? FontWeight.w700 : null,
  );

  TextStyle heading(int level, Color ink) => TextStyle(
    color: ink,
    fontSize: const [19.0, 17.0, 15.5, 14.5, 14.0, 14.0][level.clamp(1, 6) - 1],
    height: 1.3,
    fontWeight: level <= 3 ? FontWeight.w700 : FontWeight.w600,
  );

  /// The style of [run] on top of [base].
  TextStyle run(MarkupText run, TextStyle base) {
    var style = base;
    if (run.bold) style = style.copyWith(fontWeight: FontWeight.w700);
    if (run.italic) style = style.copyWith(fontStyle: FontStyle.italic);
    if (run.code) {
      style = style.copyWith(
        fontFamily: 'monospace',
        fontSize: (base.fontSize ?? 14) * 0.9,
        backgroundColor: codeTint,
      );
    }
    final isLink = run.link != null && MarkupView.linkTarget(run.link!) != null;
    if (isLink) style = style.copyWith(color: link);
    if (isLink || run.strike) {
      style = style.copyWith(
        decoration: TextDecoration.combine([
          if (isLink) TextDecoration.underline,
          if (run.strike) TextDecoration.lineThrough,
        ]),
        decorationColor: style.color,
      );
    }
    return style;
  }
}

/// Builds one bubble's blocks, collecting its links' tap recognizers.
class _Blocks {
  _Blocks(this.look, this.recognizers);

  final _Look look;
  final List<TapGestureRecognizer> recognizers;

  /// Lists and quotes nested deeper than this stop indenting, so odd
  /// nesting never squeezes the bubble's text to nothing.
  static const int maxIndent = 4;

  /// A table shows this many rows and columns at most.
  static const int maxRows = 100;
  static const int maxColumns = 20;

  Widget column(List<MarkupBlock> blocks, int depth, {bool quoted = false}) {
    final children = <Widget>[];
    for (final block in blocks) {
      if (block is MarkupParagraph && block.inlines.isEmpty) continue;
      if (children.isNotEmpty) {
        children.add(SizedBox(height: block is MarkupHeading ? 12 : 8));
      }
      children.add(_block(block, depth, quoted));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _block(MarkupBlock block, int depth, bool quoted) {
    final ink = quoted ? look.muted : look.color;
    return switch (block) {
      MarkupHeading(:final level, :final inlines) => _inlines(
        inlines,
        look.heading(level, ink),
      ),
      MarkupParagraph(:final inlines) => _inlines(
        inlines,
        look.body.copyWith(color: ink),
      ),
      MarkupQuote(:final blocks) => Container(
        padding: EdgeInsetsDirectional.only(start: depth < maxIndent ? 10 : 0),
        decoration: BoxDecoration(
          border: BorderDirectional(
            start: BorderSide(color: look.line, width: 3),
          ),
        ),
        child: column(blocks, depth + 1, quoted: true),
      ),
      MarkupList() => _list(block, depth, quoted),
      MarkupCode(:final text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: look.tint,
          borderRadius: BorderRadius.circular(8),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(text, style: look.code),
        ),
      ),
      MarkupRule() => Divider(height: 8, thickness: 1, color: look.line),
      MarkupTable() => _table(block, ink),
    };
  }

  Widget _list(MarkupList list, int depth, bool quoted) {
    final style = look.body.copyWith(color: quoted ? look.muted : look.color);
    const bullets = ['•', '◦', '▪'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < list.items.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (depth < maxIndent)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: list.ordered ? 22 : 14,
                    ),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(end: 4),
                      child: switch (list.items[i].checked) {
                        final checked? => Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            checked
                                ? Icons.check_box_rounded
                                : Icons.check_box_outline_blank_rounded,
                            size: 16,
                            color: look.muted,
                          ),
                        ),
                        null => Text(
                          list.ordered
                              ? '${list.start + i}.'
                              : bullets[depth % bullets.length],
                          style: style,
                        ),
                      },
                    ),
                  ),
                Expanded(
                  child: column(
                    list.items[i].blocks,
                    depth + 1,
                    quoted: quoted,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _table(MarkupTable table, Color ink) {
    final columns = math.min(table.align.length, maxColumns);
    if (columns == 0) return const SizedBox.shrink();
    final rows = table.rows.take(maxRows).toList();
    final hidden = table.rows.length - rows.length;

    TableRow row(List<List<MarkupInline>> cells, {bool header = false}) =>
        TableRow(
          decoration: header ? BoxDecoration(color: look.tint) : null,
          children: [
            for (var c = 0; c < columns; c++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: ConstrainedBox(
                  // A long cell wraps instead of making its column endless.
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: _inlines(
                    c < cells.length ? cells[c] : const [],
                    look.cell(ink, header: header),
                    align: switch (table.align[c]) {
                      MarkupAlign.center => TextAlign.center,
                      MarkupAlign.right => TextAlign.end,
                      MarkupAlign.left || MarkupAlign.none => TextAlign.start,
                    },
                  ),
                ),
              ),
          ],
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Table(
            border: TableBorder.all(color: look.line, width: 0.8),
            defaultColumnWidth: const IntrinsicColumnWidth(),
            children: [
              if (table.header.isNotEmpty) row(table.header, header: true),
              for (final cells in rows) row(cells),
            ],
          ),
        ),
        if (hidden > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              hidden == 1 ? '1 more row' : '$hidden more rows',
              style: look.note,
            ),
          ),
      ],
    );
  }

  Widget _inlines(
    List<MarkupInline> inlines,
    TextStyle style, {
    TextAlign? align,
  }) {
    final spans = <InlineSpan>[];
    for (final inline in inlines) {
      switch (inline) {
        case MarkupText(:final text, :final link):
          if (text.isEmpty) continue;
          final target = link == null ? null : MarkupView.linkTarget(link);
          TapGestureRecognizer? recognizer;
          if (target != null) {
            recognizer = TapGestureRecognizer()..onTap = () => _open(target);
            recognizers.add(recognizer);
          }
          spans.add(
            TextSpan(
              text: text,
              style: look.run(inline, style),
              recognizer: recognizer,
            ),
          );
        case MarkupImage(:final alt):
          // Pictures are not fetched; their description stands in.
          if (alt.isNotEmpty) {
            spans.add(
              TextSpan(
                text: alt,
                style: style.copyWith(fontStyle: FontStyle.italic),
              ),
            );
          }
        case MarkupBreak():
          spans.add(const TextSpan(text: '\n'));
      }
    }
    return Text.rich(
      TextSpan(style: style, children: spans),
      textAlign: align,
    );
  }

  /// Opens a web or e-mail link in another app; anything else was never
  /// given a recognizer ([MarkupView.linkTarget]).
  static void _open(Uri target) {
    unawaited(
      launchUrl(
        target,
        mode: LaunchMode.externalApplication,
      ).catchError((Object _) => false),
    );
  }
}
