import 'package:flutter/material.dart';
import 'package:flutter_sheet_core/flutter_sheet_core.dart';

final _lambda = RegExp(r'^=?(?:_xlfn\.)?LAMBDA\s*\(', caseSensitive: false);

bool isNamedFunction(SheetName name) => _lambda.hasMatch(name.refersTo.trim());

/// Excel stores a prefix on parameter names. Leave quoted text and sheet
/// references intact when exposing the editable formula.
String _display(String body) {
  final formula = body.trim().replaceFirst(_lambda, '=LAMBDA(');
  return formula.replaceAllMapped(
    RegExp(
      r""""(?:[^"]|"")*"|'(?:[^']|'')*'|\b_xlpm\.""",
      caseSensitive: false,
    ),
    (m) => m[0]!.startsWith('_') ? '' : m[0]!,
  );
}

class NamedFunctionDialog extends StatefulWidget {
  const NamedFunctionDialog({
    super.key,
    required this.book,
    required this.sheet,
    this.existing,
    required this.save,
  });
  final WorkbookInfo book;
  final int sheet;
  final SheetName? existing;
  final Future<bool> Function(Map<String, Object?>) save;

  @override
  State<NamedFunctionDialog> createState() => _NamedFunctionDialogState();
}

class _NamedFunctionDialogState extends State<NamedFunctionDialog> {
  final form = GlobalKey<FormState>();
  late String name = widget.existing?.name ?? '';
  late String body = widget.existing == null
      ? ''
      : _display(widget.existing!.refersTo);
  late bool local = widget.existing?.sheet != null;
  bool busy = false;
  String? error;

  Future<void> _submit() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    final saved = await widget.save({
      'op': 'defineName',
      'name': name.trim(),
      'sheet': local ? widget.sheet : null,
      'refersTo': body.trim(),
    });
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context);
    } else {
      setState(() {
        busy = false;
        error = 'Check the function name, parameters and formula.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final create = widget.existing == null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(create ? 'New function' : 'Edit function'),
        content: SizedBox(
          width: 440,
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: name,
                  enabled: create && !busy,
                  autofocus: create,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'Function name',
                    hintText: 'Square',
                  ),
                  onChanged: (v) => name = v,
                  validator: (v) {
                    final text = v!.trim();
                    if (text.isEmpty) return 'Enter a name.';
                    if (create &&
                        widget.book.names.any(
                          (n) =>
                              n.sheet == (local ? widget.sheet : null) &&
                              n.name.toUpperCase() == text.toUpperCase(),
                        )) {
                      return 'This name is already in use.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: body,
                  minLines: 2,
                  maxLines: 6,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'Formula',
                    hintText: '=LAMBDA(x,x*x)',
                    alignLabelWithHint: true,
                  ),
                  onChanged: (v) => body = v,
                  validator: (v) => _lambda.hasMatch(v!.trim())
                      ? null
                      : 'Start the formula with =LAMBDA(',
                ),
                const SizedBox(height: 12),
                const Text(
                  'Try naming =LAMBDA(x,x*x) Square. Enter =Square(3) in a cell to get 9.',
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: local,
                  title: Text(
                    'Only on ${widget.book.sheets[widget.sheet].name}',
                  ),
                  onChanged: create && !busy
                      ? (v) => setState(() => local = v)
                      : null,
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: busy ? null : _submit,
            child: Text(busy ? 'Calculating…' : 'Apply'),
          ),
        ],
      ),
    );
  }
}
