import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Asks for a whole number between [min] and [max]. Returns null if cancelled.
Future<int?> askNumber(
  BuildContext context, {
  required String title,
  required int min,
  required int max,
  required int current,
  String? hint,
}) {
  return showDialog<int>(
    context: context,
    builder: (_) => _NumberDialog(title: title, min: min, max: max, current: current, hint: hint),
  );
}

class _NumberDialog extends StatefulWidget {
  final String title;
  final int min;
  final int max;
  final int current;
  final String? hint;
  const _NumberDialog({required this.title, required this.min, required this.max, required this.current, this.hint});

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final _text = TextEditingController(text: '${widget.current}')
    ..selection = TextSelection(baseOffset: 0, extentOffset: '${widget.current}'.length);
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final v = int.tryParse(_text.text.trim());
    if (v == null || v < widget.min || v > widget.max) {
      setState(() => _error = 'Enter a number from ${widget.min} to ${widget.max}');
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _text,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.headlineMedium,
        decoration: InputDecoration(
          helperText: widget.hint ?? '${widget.min}–${widget.max}',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Set')),
      ],
    );
  }
}
