import 'package:flutter/material.dart';

import '../protocol/messages.dart';
import '../radio_controller.dart';

/// Range preset, transmit power and echo-test settings (stored on the board).
class SettingsSheet extends StatelessWidget {
  final RadioController controller;
  const SettingsSheet({super.key, required this.controller});

  static Future<void> show(BuildContext context, RadioController controller) {
    return showModalBottomSheet(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(top: false, child: SettingsSheet(controller: controller)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.status;
        if (s == null) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Connect to a radio to change its settings.'),
          );
        }
        final textTheme = Theme.of(context).textTheme;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (s.supportsChannels && !s.supportsNames)
                const Card(
                  color: Color(0xFF5D4037),
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Radio names need a LoRa CB update (v3). Until then this radio '
                        'will miss parts of transmissions from radios that have a name.'),
                  ),
                ),
              if (s.supportsNames) ...[
                Text('Radio name', style: textTheme.titleMedium),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.badge_outlined),
                  title: Text(s.radioName.isEmpty ? 'Not set (shows as ${s.nodeLabel})' : s.radioName),
                  subtitle: const Text('Others see this when you talk'),
                  trailing: const Icon(Icons.edit),
                  onTap: () => _editName(context, s.radioName),
                ),
                const Divider(),
              ],
              if (s.supportsLocalAudio) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.speaker_phone),
                  title: const Text('Speaker & mic on this radio'),
                  subtitle: Text(!s.localAudioEnabled
                      ? 'For a speaker, mic and talk button wired to the radio (works without a phone)'
                      : s.localAudioRunning
                          ? 'On — hold the radio\'s talk button to speak'
                          : 'Turned on but not running — the radio may be short on memory'),
                  value: s.localAudioEnabled,
                  onChanged: (v) => _confirmLocalAudio(context, v),
                ),
                if (s.localAudioEnabled && s.localAudioRunning)
                  Row(children: [
                    const Icon(Icons.volume_down),
                    Expanded(
                      child: _VolumeSlider(
                        initial: s.volume,
                        onDone: (v) => controller.setLocalAudio(volume: v),
                      ),
                    ),
                    const Icon(Icons.volume_up),
                  ]),
                const Divider(),
              ],
              Text('Range', style: textTheme.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                segments: [
                  for (var i = 0; i < presetNames.length && i < s.presetCount; i++)
                    ButtonSegment(value: i, label: Text(presetNames[i])),
                ],
                selected: {s.preset},
                onSelectionChanged: (v) => controller.applyConfig(preset: v.first),
              ),
              const SizedBox(height: 4),
              Text(
                s.preset < presetHints.length ? presetHints[s.preset] : '',
                style: textTheme.bodySmall,
              ),
              const Text('Everyone on the channel must use the same range setting.',
                  style: TextStyle(color: Colors.amber)),
              const SizedBox(height: 20),
              Text('Transmit power', style: textTheme.titleMedium),
              RadioGroup<int>(
                groupValue: _nearestPower(s.txPower),
                onChanged: (v) => controller.applyConfig(txPower: v),
                child: Column(children: [
                  for (final entry in powerLevels.entries)
                    RadioListTile<int>(dense: true, title: Text(entry.key), value: entry.value),
                ]),
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                title: const Text('Echo test'),
                subtitle: const Text(
                    'Plays your voice back through the board\'s codec instead of transmitting. '
                    'Use it to test with one radio.'),
                value: s.echo,
                onChanged: (v) => controller.applyConfig(echo: v),
              ),
              if (s.installed.isNotEmpty) ...[
                const Divider(),
                Text('Switch firmware', style: textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Restart this radio as a Meshtastic or MeshCore node. '
                  'To come back to LoRa CB, hold the PRG button on the radio for 8 seconds.',
                  style: textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                for (final fw in OtherFirmware.values)
                  if (s.installed.contains(fw))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.swap_horiz),
                        label: Text('Switch to ${fw.label}'),
                        onPressed: () => _confirmSwitch(context, fw),
                      ),
                    ),
              ],
              const Divider(),
              Text('Radio ID ${s.nodeLabel}  •  firmware v${s.firmware}  •  '
                  'battery ${(s.batteryMv / 1000).toStringAsFixed(2)} V',
                  style: textTheme.bodySmall),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmLocalAudio(BuildContext context, bool enable) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(enable ? 'Turn on the radio\'s speaker & mic?' : 'Turn off the radio\'s speaker & mic?'),
        content: Text(enable
            ? 'Only do this if a mic (INMP441), amp (MAX98357A) and talk button are wired to the radio. '
                'The radio restarts and this app reconnects.'
            : 'The radio restarts and this app reconnects.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restart radio')),
        ],
      ),
    );
    if (ok == true) await controller.setLocalAudio(enabled: enable);
  }

  Future<void> _editName(BuildContext context, String current) async {
    final text = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Radio name'),
        content: TextField(
          controller: text,
          autofocus: true,
          maxLength: radioNameMaxLength,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            hintText: 'e.g. Alex, Base Camp',
            helperText: 'Letters, numbers and symbols (no emoji). Empty = use the radio ID.',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, text.text), child: const Text('Save')),
        ],
      ),
    );
    text.dispose();
    if (name != null) await controller.setRadioName(name);
  }

  Future<void> _confirmSwitch(BuildContext context, OtherFirmware fw) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Switch to ${fw.label}?'),
        content: Text(
          'The radio will restart as a ${fw.label} node and this app will disconnect. '
          'Use the ${fw.label} app to talk to it.\n\n'
          'To come back to LoRa CB: hold the PRG button on the radio for 8 seconds '
          '(the white LED blinks fast just before it switches).',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Switch')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    Navigator.of(context).pop(); // close the settings sheet
    await controller.switchFirmware(fw);
  }

  int _nearestPower(int dbm) {
    var best = powerLevels.values.first;
    for (final v in powerLevels.values) {
      if ((v - dbm).abs() < (best - dbm).abs()) best = v;
    }
    return best;
  }
}

/// Volume slider that only sends to the radio when the finger lifts.
class _VolumeSlider extends StatefulWidget {
  final int initial;
  final ValueChanged<int> onDone;
  const _VolumeSlider({required this.initial, required this.onDone});

  @override
  State<_VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends State<_VolumeSlider> {
  late double _value = widget.initial.toDouble();

  @override
  Widget build(BuildContext context) {
    return Slider(
      value: _value,
      min: 0,
      max: 100,
      divisions: 20,
      label: '${_value.round()}%',
      onChanged: (v) => setState(() => _value = v),
      onChangeEnd: (v) => widget.onDone(v.round()),
    );
  }
}
