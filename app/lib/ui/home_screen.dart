import 'package:flutter/material.dart';

import '../protocol/messages.dart';
import '../radio_controller.dart';
import 'connect_sheet.dart';
import 'favorites_screen.dart';
import 'number_dialog.dart';
import 'ptt_button.dart';
import 'settings_sheet.dart';

class HomeScreen extends StatelessWidget {
  final RadioController controller;
  const HomeScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final connected = controller.linkState == LinkState.connected;
        final link = controller.pendingLink;
        if (link != null) {
          controller.pendingLink = null; // handle once
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) importLink(context, controller, link);
          });
        }
        return Scaffold(
          appBar: AppBar(
            title: const Text('LoRa CB'),
            actions: [
              IconButton(
                icon: const Icon(Icons.star),
                tooltip: 'Saved channels',
                onPressed: () => FavoritesScreen.show(context, controller),
              ),
              IconButton(
                icon: const Icon(Icons.tune),
                tooltip: 'Radio settings',
                onPressed: connected
                    ? () => SettingsSheet.show(context, controller)
                    : null,
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                _ConnectionBar(controller: controller),
                if (controller.lastError != null)
                  _ErrorBanner(controller: controller),
                // Scrolls instead of hiding under the talk button when space is short.
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: box.maxHeight),
                        child: Center(
                          child: connected && controller.status != null
                              ? _RadioFace(controller: controller, status: controller.status!)
                              : _Disconnected(controller: controller),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 20, top: 8),
                  child: PttButton(
                    // ~22% of the screen height, between 140 and 230 px.
                    size: (MediaQuery.sizeOf(context).height * 0.22).clamp(140.0, 230.0),
                    enabled: connected,
                    held: controller.pttHeld,
                    onAir: controller.onAir,
                    onPress: controller.pressPtt,
                    onRelease: controller.releasePtt,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Full-width, colour-coded Bluetooth status: green connected, amber connecting, red not connected.
class _ConnectionBar extends StatelessWidget {
  final RadioController controller;
  const _ConnectionBar({required this.controller});

  @override
  Widget build(BuildContext context) {
    final state = controller.linkState;
    final (
      Color color,
      IconData icon,
      String title,
      String subtitle,
    ) = switch (state) {
      LinkState.connected => (
        Colors.green.shade600,
        Icons.bluetooth_connected,
        // The board's own name; Android may cache an old Bluetooth name for the same radio.
        'Connected  •  ${controller.status?.displayName ?? controller.deviceName ?? 'radio'}',
        _signalText(controller.bleRssi),
      ),
      LinkState.connecting => (
        Colors.amber.shade700,
        Icons.bluetooth_searching,
        'Connecting to ${controller.deviceName ?? 'radio'}…',
        'Keep the radio close to the phone',
      ),
      LinkState.disconnected => (
        Colors.red.shade700,
        Icons.bluetooth_disabled,
        'Not connected',
        'Tap here to find your radio',
      ),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: state == LinkState.disconnected
              ? () => ConnectSheet.show(context, controller)
              : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                state == LinkState.connecting
                    ? const SizedBox(
                        width: 32,
                        height: 32,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: Colors.white,
                        ),
                      )
                    : Icon(icon, size: 32, color: Colors.white),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
                if (state == LinkState.connected) ...[
                  _SignalBars(rssi: controller.bleRssi),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.link_off, color: Colors.white),
                    tooltip: 'Disconnect',
                    onPressed: controller.disconnect,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _signalText(int? rssi) {
    if (rssi == null) return 'Bluetooth signal: checking…';
    final quality = rssi >= -60
        ? 'excellent'
        : rssi >= -75
        ? 'good'
        : rssi >= -88
        ? 'weak'
        : 'very weak';
    return 'Bluetooth: $quality ($rssi dBm)';
  }
}

/// Four signal bars for the phone-to-board Bluetooth link.
class _SignalBars extends StatelessWidget {
  final int? rssi;
  const _SignalBars({required this.rssi});

  int get _bars {
    final r = rssi;
    if (r == null) return 0;
    if (r >= -60) return 4;
    if (r >= -75) return 3;
    if (r >= -88) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 4; i++)
          Container(
            width: 6,
            height: 8.0 + i * 6,
            margin: const EdgeInsets.only(left: 3),
            decoration: BoxDecoration(
              color: i < _bars
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final RadioController controller;
  const _ErrorBanner({required this.controller});

  @override
  Widget build(BuildContext context) {
    return MaterialBanner(
      content: Text(controller.lastError!),
      actions: [
        TextButton(onPressed: controller.clearError, child: const Text('OK')),
      ],
    );
  }
}

class _Disconnected extends StatelessWidget {
  final RadioController controller;
  const _Disconnected({required this.controller});

  @override
  Widget build(BuildContext context) {
    final connecting = controller.linkState == LinkState.connecting;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.settings_input_antenna, size: 64),
            const SizedBox(height: 16),
            Text(
              connecting
                  ? 'Connecting to ${controller.deviceName ?? 'radio'}…'
                  : 'No radio connected',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            if (!connecting)
              FilledButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                label: const Text('Find my radio'),
                onPressed: () => ConnectSheet.show(context, controller),
              ),
          ],
        ),
      ),
    );
  }
}

class _RadioFace extends StatelessWidget {
  final RadioController controller;
  final BoardStatus status;
  const _RadioFace({required this.controller, required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rx = controller.lastRx;
    final presetName = status.preset < presetNames.length
        ? presetNames[status.preset]
        : '?';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton.filledTonal(
                iconSize: 36,
                icon: const Icon(Icons.chevron_left),
                onPressed: controller.pttHeld
                    ? null
                    : () => controller.stepChannel(-1),
              ),
              const SizedBox(width: 16),
              Column(
                children: [
                  Text('CHANNEL', style: theme.textTheme.labelLarge),
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: controller.pttHeld
                        ? null
                        : () async {
                            final v = await askNumber(context,
                                title: 'Go to channel', min: 1, max: status.channelCount, current: status.channel);
                            if (v != null) await controller.setChannel(v);
                          },
                    child: Text(
                      status.channel.toString().padLeft(2, '0'),
                      style: theme.textTheme.displayLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Text('tap to type', style: theme.textTheme.labelSmall),
                ],
              ),
              const SizedBox(width: 16),
              IconButton.filledTonal(
                iconSize: 36,
                icon: const Icon(Icons.chevron_right),
                onPressed: controller.pttHeld
                    ? null
                    : () => controller.stepChannel(1),
              ),
            ],
          ),
          Text(
            '${status.frequencyLabel}  •  $presetName range',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          if (!status.supportsChannels)
            const Card(
              color: Color(0xFF5D4037),
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'This radio has old LoRa CB firmware (v1). Sub-channels, coded channels and HD voice '
                  'need an update — plug it into the PC. It also can\'t hear radios that are already updated.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: controller.pttHeld
                      ? null
                      : () => controller.stepSubchannel(-1),
                ),
                TextButton(
                  onPressed: controller.pttHeld
                      ? null
                      : () async {
                          final v = await askNumber(context,
                              title: 'Sub-channel', min: 0, max: 99, current: status.subchannel, hint: '0 = off, 1–99');
                          if (v != null) await controller.setSubchannel(v);
                        },
                  child: Text(
                    status.subchannel == 0
                        ? 'Sub-channel off'
                        : 'Sub ${status.subchannel.toString().padLeft(2, '0')}',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: controller.pttHeld
                      ? null
                      : () => controller.stepSubchannel(1),
                ),
              ],
            ),
            ActionChip(
              avatar: Icon(
                status.coded ? Icons.lock : Icons.star_outline,
                size: 18,
                color: status.coded ? Colors.amber : null,
              ),
              label: Text(
                controller.activeProfile?.name ??
                    (status.coded
                        ? 'Coded channel'
                        : 'Open channel — tap for saved channels'),
              ),
              onPressed: () => FavoritesScreen.show(context, controller),
            ),
            Text(status.voiceQuality, style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 16),
          _StatusLine(controller: controller, rx: rx),
          if (status.echo)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Chip(
                avatar: Icon(Icons.loop, size: 18),
                label: Text('Echo test on — not transmitting'),
              ),
            ),
          const SizedBox(height: 8),
          Text(
            'You are "${status.displayName}"  •  battery ${(status.batteryMv / 1000).toStringAsFixed(2)} V',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  final RadioController controller;
  final RxPacketInfo? rx;
  const _StatusLine({required this.controller, required this.rx});

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String text, Color color) = switch (controller) {
      _ when controller.pttHeld => (
        Icons.wifi_tethering,
        'Transmitting',
        Colors.redAccent,
      ),
      _ when controller.receiving && rx != null => (
        Icons.volume_up,
        'Hearing ${rx!.senderLabel}   ${rx!.rssi} dBm  SNR ${rx!.snr.toStringAsFixed(1)}',
        Colors.lightGreenAccent,
      ),
      _ => (
        Icons.hearing,
        rx == null
            ? 'Listening…'
            : 'Listening…  last heard ${rx!.senderLabel} (${rx!.rssi} dBm)',
        Colors.white70,
      ),
    };
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Flexible(
          child: Text(text, style: TextStyle(color: color, fontSize: 16)),
        ),
      ],
    );
  }
}
