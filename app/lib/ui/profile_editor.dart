import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../model/channel_profile.dart';
import '../protocol/messages.dart';
import 'number_dialog.dart';

enum _KeyMode { open, keep, random, passphrase }

/// Create or edit a saved channel. Returns the edited profile, or null if cancelled.
class ProfileEditor extends StatefulWidget {
  final ChannelProfile initial;
  final int channelCount;
  const ProfileEditor({super.key, required this.initial, required this.channelCount});

  static Future<ChannelProfile?> show(BuildContext context, ChannelProfile initial, int channelCount) {
    return Navigator.of(context).push<ChannelProfile>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => ProfileEditor(initial: initial, channelCount: channelCount),
    ));
  }

  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  late final TextEditingController _name = TextEditingController(text: widget.initial.name);
  final _pass = TextEditingController();
  late int _channel = widget.initial.channel;
  late int _sub = widget.initial.subchannel;
  late int _preset = widget.initial.preset;
  late _KeyMode _keyMode = widget.initial.isCoded ? _KeyMode.keep : _KeyMode.open;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _pass.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the channel a name');
      return;
    }
    Uint8List? key;
    switch (_keyMode) {
      case _KeyMode.open:
        key = null;
      case _KeyMode.keep:
        key = widget.initial.key;
      case _KeyMode.random:
        key = ChannelProfile.randomKey();
      case _KeyMode.passphrase:
        final pass = _pass.text;
        if (pass.length < 6) {
          setState(() => _error = 'Use a passphrase of at least 6 characters');
          return;
        }
        key = ChannelProfile.keyFromPassphrase(pass);
    }
    Navigator.of(context).pop(ChannelProfile(
      id: widget.initial.id,
      name: name,
      channel: _channel,
      subchannel: _sub,
      preset: _preset,
      key: key,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Channel'),
        actions: [TextButton(onPressed: _save, child: const Text('SAVE'))],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Family, Hunting camp'),
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 20),
            _Stepper(
              label: 'Channel',
              value: _channel,
              min: 1,
              max: widget.channelCount,
              onChanged: (v) => setState(() => _channel = v),
            ),
            _Stepper(
              label: 'Sub-channel',
              value: _sub,
              min: 0,
              max: ChannelProfile.maxSubchannel,
              display: (v) => v == 0 ? 'Off' : v.toString().padLeft(2, '0'),
              onChanged: (v) => setState(() => _sub = v),
            ),
            Text(
              'Sub-channels work like privacy codes: you only hear people on the same code. '
              '"Off" hears everyone on the channel. Anyone can still set your code — use a key for privacy.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 20),
            Text('Range', style: text.titleSmall),
            const SizedBox(height: 6),
            SegmentedButton<int>(
              segments: [
                for (var i = 0; i < presetNames.length; i++) ButtonSegment(value: i, label: Text(presetNames[i])),
              ],
              selected: {_preset},
              onSelectionChanged: (v) => setState(() => _preset = v.first),
            ),
            Text(presetHints[_preset], style: text.bodySmall),
            const SizedBox(height: 20),
            Text('Encryption', style: text.titleSmall),
            RadioGroup<_KeyMode>(
              groupValue: _keyMode,
              onChanged: (v) => setState(() => _keyMode = v ?? _KeyMode.open),
              child: Column(children: [
                const RadioListTile(
                  value: _KeyMode.open,
                  title: Text('Open'),
                  subtitle: Text('Anyone on this channel can listen'),
                ),
                if (widget.initial.isCoded)
                  RadioListTile(
                    value: _KeyMode.keep,
                    title: const Text('Keep current key'),
                    subtitle: Text('Key fingerprint ${widget.initial.keyHash!.toRadixString(16).padLeft(2, '0')}'),
                  ),
                const RadioListTile(
                  value: _KeyMode.random,
                  title: Text('New random key'),
                  subtitle: Text('Strongest. Share it with the QR code'),
                ),
                const RadioListTile(
                  value: _KeyMode.passphrase,
                  title: Text('Passphrase'),
                  subtitle: Text('Everyone types the same words'),
                ),
              ]),
            ),
            if (_keyMode == _KeyMode.passphrase)
              TextField(
                controller: _pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Passphrase'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  final String label;
  final int value;
  final int min;
  final int max;
  final String Function(int)? display;
  final ValueChanged<int> onChanged;

  const _Stepper({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.display,
  });

  @override
  Widget build(BuildContext context) {
    final span = max - min + 1;
    int wrap(int v) => (v - min) % span + min;
    return Row(
      children: [
        Expanded(child: Text(label, style: Theme.of(context).textTheme.titleSmall)),
        IconButton.filledTonal(icon: const Icon(Icons.remove), onPressed: () => onChanged(wrap(value - 1))),
        SizedBox(
          width: 72,
          child: TextButton(
            onPressed: () async {
              final v = await askNumber(context, title: label, min: min, max: max, current: value);
              if (v != null) onChanged(v);
            },
            child: Text(
              display?.call(value) ?? value.toString().padLeft(2, '0'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
        ),
        IconButton.filledTonal(icon: const Icon(Icons.add), onPressed: () => onChanged(wrap(value + 1))),
      ],
    );
  }
}
