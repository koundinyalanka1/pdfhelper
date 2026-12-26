import 'dart:io';

import 'package:flutter/material.dart';

import '../providers/theme_provider.dart';
import '../screens/ai_screen.dart';
import '../services/recognized_text_store.dart';
import 'reopenable_document.dart';

/// The AI's floating button: a violet orb ringed with the colours people
/// know AI by and glowing, with "AI" and a sparkle on it. The home screen
/// floats it over every tab to open the assistant's chat, and document
/// screens float it over the page to ask about their file ([AskAiOverlay]).
///
/// It stays still: a button that never stops moving would drain the
/// battery and keep every screen it is on from ever settling.
class AiFab extends StatelessWidget {
  const AiFab({super.key, required this.tooltip, required this.onPressed});

  /// Also the button's spoken label.
  final String tooltip;
  final VoidCallback onPressed;

  /// The AI's colour, as on its own screen.
  static const Color accent = Color(0xFF7C4DFF);

  /// The ring: blue, cyan, the AI's violet and magenta, round the orb.
  static const SweepGradient ring = SweepGradient(
    colors: [
      Color(0xFF2979FF),
      Color(0xFF00E5FF),
      accent,
      Color(0xFFD500F9),
      Color(0xFF2979FF),
    ],
  );

  static const double _size = 56;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: _size,
    // The colours lie under a see-through button, which keeps the button's
    // ripple, focus and tap target.
    child: Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: ring,
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: 0.45),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
          ),
        ),
        // The core the word sits on is one colour, not a gradient, so the
        // word reads on it (4.8:1) wherever it is measured.
        const Positioned.fill(
          child: Padding(
            padding: EdgeInsets.all(3),
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
            ),
          ),
        ),
        FloatingActionButton(
          // No hero. The home screen keeps a copy on Scan as well as its
          // own, and two heroes with one tag fail Flutter's check whenever
          // a page opens; a document screen's button has no page to fly to.
          heroTag: null,
          tooltip: tooltip,
          onPressed: onPressed,
          backgroundColor: Colors.transparent,
          foregroundColor: Colors.white,
          splashColor: Colors.white24,
          elevation: 0,
          focusElevation: 0,
          hoverElevation: 0,
          highlightElevation: 0,
          shape: const CircleBorder(),
          child: const _AiMark(),
        ),
      ],
    ),
  );
}

/// "AI" with a sparkle at its shoulder. The word stays centred on the
/// button; the sparkle sits just outside it.
class _AiMark extends StatelessWidget {
  const _AiMark();

  @override
  Widget build(BuildContext context) => const Stack(
    clipBehavior: Clip.none,
    children: [
      Text(
        'AI',
        style: TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
        ),
      ),
      Positioned(
        top: -3,
        right: -10,
        child: CustomPaint(size: Size.square(9), painter: _SparklePainter()),
      ),
    ],
  );
}

/// A four-pointed star, drawn rather than a font's character so that it
/// shows the same on every phone.
class _SparklePainter extends CustomPainter {
  const _SparklePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    // The sides curve in towards the middle.
    final k = r * 0.12;
    final path = Path()
      ..moveTo(c.dx, c.dy - r)
      ..quadraticBezierTo(c.dx + k, c.dy - k, c.dx + r, c.dy)
      ..quadraticBezierTo(c.dx + k, c.dy + k, c.dx, c.dy + r)
      ..quadraticBezierTo(c.dx - k, c.dy + k, c.dx - r, c.dy)
      ..quadraticBezierTo(c.dx - k, c.dy - k, c.dx, c.dy - r)
      ..close();
    canvas.drawPath(path, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_SparklePainter oldDelegate) => false;
}

/// [child] with the "Ask AI" button floating at its bottom end corner, as a
/// Scaffold floats one, but inside the content: a screen's toolbars below
/// it stay uncovered. Hidden while [visible] is false, and while the
/// keyboard is up, so it never sits on the text being typed.
class AskAiOverlay extends StatefulWidget {
  const AskAiOverlay({
    super.key,
    required this.child,
    required this.onPressed,
    this.visible = true,
  });

  final Widget child;
  final VoidCallback onPressed;
  final bool visible;

  @override
  State<AskAiOverlay> createState() => _AskAiOverlayState();
}

class _AskAiOverlayState extends State<AskAiOverlay>
    with WidgetsBindingObserver {
  bool _keyboard = false;

  // Read from the window, not MediaQuery: a Scaffold takes the keyboard out
  // of its body's MediaQuery once it has made room for it.
  bool get _keyboardUp => View.of(context).viewInsets.bottom > 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = _keyboardUp;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final up = _keyboardUp;
    if (up != _keyboard) setState(() => _keyboard = up);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (widget.visible && !_keyboard)
        PositionedDirectional(
          end: kFloatingActionButtonMargin,
          bottom: kFloatingActionButtonMargin,
          child: AiFab(tooltip: 'Ask AI', onPressed: widget.onPressed),
        ),
    ],
  );
}

/// Opens the AI on the document a screen shows.
///
/// The AI reads the file on disk and saves its edits into it, so a screen
/// with [unsaved] changes first asks to [save] them, and stops if that is
/// declined or fails. [path] is read after saving, since a save can move
/// the file. When the AI has changed the file, the screen opens it again
/// ([ReopenableDocument]) to show the edits, so that a later save cannot
/// quietly undo them.
Future<void> askAiAboutDocument(
  BuildContext context, {
  required String Function() path,
  String password = '',
  int? visiblePage,
  String? selection,
  RecognizedText? recognized,
  ValueChanged<RecognizedText>? onRecognized,
  void Function(int page, String quote)? onPdfSource,
  ValueChanged<String>? onSheetSource,
  bool unsaved = false,
  Future<bool> Function()? save,
}) async {
  if (unsaved) {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = AppColors.of(dialogContext);
        return AlertDialog(
          backgroundColor: colors.cardBackground,
          title: Text(
            'Save the document first?',
            style: TextStyle(color: colors.textPrimary),
          ),
          content: Text(
            'The AI reads and edits the saved file, so the document needs to '
            'be saved before you ask it.',
            style: TextStyle(color: colors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(backgroundColor: AiFab.accent),
              child: const Text('Save and ask'),
            ),
          ],
        );
      },
    );
    if (proceed != true || save == null || !context.mounted) return;
    if (!await save() || !context.mounted) return;
  }

  final file = path();
  final before = _stamp(file);
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => AiScreen(
        documentPath: file,
        password: password,
        visiblePage: visiblePage,
        selection: selection,
        recognized: recognized,
        onRecognized: onRecognized,
        onPdfSource: onPdfSource,
        onSheetSource: onSheetSource == null
            ? null
            : (range) {
                if (!context.mounted || _stamp(file) != before) return false;
                onSheetSource(range);
                return true;
              },
      ),
    ),
  );
  if (!context.mounted || _stamp(file) == before) return;

  final messenger = ScaffoldMessenger.maybeOf(context);
  final reopened = ReopenableDocument.reopen(context, file);
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        reopened
            ? "Showing the AI's changes"
            : 'The AI changed this file. Open it again to see its changes.',
      ),
    ),
  );
}

/// When [path] was last written and how big it is, or null when it is gone.
(DateTime, int)? _stamp(String path) {
  try {
    final stat = File(path).statSync();
    if (stat.type == FileSystemEntityType.notFound) return null;
    return (stat.modified, stat.size);
  } on FileSystemException {
    return null;
  }
}
