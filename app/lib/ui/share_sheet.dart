import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../model/channel_profile.dart';

/// QR code + copyable link for a channel. Scanning the QR with a phone camera opens LoRa CB.
class ShareSheet extends StatelessWidget {
  final ChannelProfile profile;
  const ShareSheet({super.key, required this.profile});

  static Future<void> show(BuildContext context, ChannelProfile profile) {
    return showModalBottomSheet(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(top: false, child: ShareSheet(profile: profile)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final link = profile.toLink();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        children: [
          Text('Share "${profile.name}"', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(profile.summary),
          const SizedBox(height: 16),
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(12),
            child: QrImageView(data: link, size: 240, backgroundColor: Colors.white),
          ),
          const SizedBox(height: 12),
          Text(
            profile.isCoded
                ? 'This QR contains the channel key. Only show it to people who should hear you.'
                : 'Scan with the phone camera to add this channel in LoRa CB.',
            textAlign: TextAlign.center,
            style: TextStyle(color: profile.isCoded ? Colors.amber : null),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Copy link'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied')));
              }
            },
          ),
        ],
      ),
    );
  }
}
