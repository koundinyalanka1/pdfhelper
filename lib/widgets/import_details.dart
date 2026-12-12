import 'package:flutter/material.dart';

/// Keep the import limitations available after the initial message fades.
/// A second save in the editor continues to use the converted copy.
Future<bool?> showImportDetails(
  BuildContext context, {
  required String source,
  required String destination,
  required List<String> warnings,
  required bool canSaveCopy,
}) {
  final label = switch (source) {
    'key' => 'Keynote',
    'numbers' => 'Numbers',
    _ => source.toUpperCase(),
  };
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      icon: const Icon(Icons.file_open_outlined),
      title: Text('$label import'),
      content: Text(warnings.join('\n\n')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Close'),
        ),
        if (canSaveCopy)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Save ${destination.toUpperCase()} copy'),
          ),
      ],
    ),
  );
}
