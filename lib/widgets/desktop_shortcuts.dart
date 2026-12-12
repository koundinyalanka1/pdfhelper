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
