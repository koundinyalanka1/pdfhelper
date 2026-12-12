import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/desktop_files.dart';

SingleActivator desktopKey(LogicalKeyboardKey key, {bool shift = false}) =>
    SingleActivator(
      key,
      control: !Platform.isMacOS,
      meta: Platform.isMacOS,
      shift: shift,
      includeRepeats: false,
    );

/// Keep text entry and native editing bindings intact. Closing a document
/// goes through the editor's normal unsaved-changes prompt.
Widget editorShortcuts(
  BuildContext context, {
  required VoidCallback? save,
  VoidCallback? saveCopy,
  required Widget child,
}) {
  if (DesktopFiles.active == null) return child;
  return CallbackShortcuts(
    bindings: {
      desktopKey(LogicalKeyboardKey.keyS): ?save,
      desktopKey(LogicalKeyboardKey.keyS, shift: true): ?saveCopy,
      desktopKey(LogicalKeyboardKey.keyW): () =>
          Navigator.of(context).maybePop(),
    },
    child: Focus(autofocus: true, skipTraversal: true, child: child),
  );
}

// A full-width message at the bottom intercepts taps on editor commands
// such as New slide. Keep the desktop toolbar usable after a save.
void showEditorMessage(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 4),
}) {
  final desktop = DesktopFiles.active != null;
  final height =
      MediaQuery.sizeOf(context).height -
      MediaQuery.viewInsetsOf(context).bottom;
  final float = desktop && height >= 340;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: float ? SnackBarBehavior.floating : null,
        margin: float ? const EdgeInsets.fromLTRB(16, 0, 16, 84) : null,
        duration: duration,
        content: float
            ? ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height / 3),
                child: SingleChildScrollView(child: Text(message)),
              )
            : Text(message),
      ),
    );
}
