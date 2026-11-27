import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../model/channel_profile.dart';
import '../protocol/messages.dart';
import '../radio_controller.dart';
import 'profile_editor.dart';
import 'share_sheet.dart';

/// Saved channels: tap to tune, edit, share as QR, or import from a link.
class FavoritesScreen extends StatelessWidget {
  final RadioController controller;
  const FavoritesScreen({super.key, required this.controller});

  static Future<void> show(BuildContext context, RadioController controller) {
    return Navigator.of(context).push(MaterialPageRoute(builder: (_) => FavoritesScreen(controller: controller)));
  }

  int get _channelCount => controller.status?.channelCount ?? 20;

  Future<void> _add(BuildContext context) async {
    final s = controller.status;
    final draft = ChannelProfile(
      id: ChannelProfile.newId(),
      name: '',
      channel: s?.channel ?? 10,
      subchannel: s?.subchannel ?? 0,
      preset: s?.preset ?? 1,
    );
    final saved = await ProfileEditor.show(context, draft, _channelCount);
    if (saved != null) await controller.saveFavorite(saved);
  }

  Future<void> _edit(BuildContext context, ChannelProfile p) async {
    final saved = await ProfileEditor.show(context, p, _channelCount);
    if (saved != null) await controller.saveFavorite(saved);
  }

  Future<void> _paste(BuildContext context) async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (!context.mounted) return;
    await importLink(context, controller, clip?.text ?? '');
  }

  Future<void> _delete(BuildContext context, ChannelProfile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${p.name}"?'),
        content: Text(p.isCoded ? 'Its key will be gone from this phone.' : 'You can add it again later.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) await controller.deleteFavorite(p.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final active = controller.activeProfile;
        final connected = controller.status != null;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Channels'),
            actions: [
              IconButton(
                icon: const Icon(Icons.content_paste),
                tooltip: 'Add from copied link',
                onPressed: () => _paste(context),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            icon: const Icon(Icons.add),
            label: const Text('New channel'),
            onPressed: () => _add(context),
          ),
          body: SafeArea(
            child: controller.favorites.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: Text(
                        'No saved channels yet.\n\nTap "New channel" to make one, or scan a friend\'s '
                        'LoRa CB QR code with your camera.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.only(bottom: 96),
                    children: [
                      for (final p in controller.favorites)
                        Card(
                          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          shape: p.id == active?.id
                              ? RoundedRectangleBorder(
                                  side: BorderSide(color: Theme.of(context).colorScheme.primary, width: 2),
                                  borderRadius: BorderRadius.circular(12),
                                )
                              : null,
                          child: ListTile(
                            leading: Icon(p.isCoded ? Icons.lock : Icons.lock_open,
                                color: p.isCoded ? Colors.amber : null),
                            title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                            subtitle: Text('${p.summary} · ${presetNames[p.preset]}'
                                '${p.id == active?.id ? '\nTuned in now' : ''}'),
                            isThreeLine: p.id == active?.id,
                            onTap: connected
                                ? () async {
                                    await controller.activateProfile(p);
                                    if (context.mounted) Navigator.of(context).pop();
                                  }
                                : null,
                            trailing: PopupMenuButton<String>(
                              onSelected: (v) {
                                if (v == 'share') ShareSheet.show(context, p);
                                if (v == 'edit') _edit(context, p);
                                if (v == 'delete') _delete(context, p);
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 'share', child: Text('Share / QR code')),
                                PopupMenuItem(value: 'edit', child: Text('Edit')),
                                PopupMenuItem(value: 'delete', child: Text('Delete')),
                              ],
                            ),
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

/// Asks the user to add a channel from a share link (QR scan, deep link or clipboard).
Future<void> importLink(BuildContext context, RadioController controller, String link) async {
  final ChannelProfile profile;
  try {
    profile = ChannelProfile.fromLink(
      link,
      channelCount: controller.status?.channelCount ?? 20,
      presetCount: presetNames.length,
    );
  } on FormatException catch (e) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    return;
  }
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Add "${profile.name}"?'),
      content: Text('${profile.summary} · ${presetNames[profile.preset]} range'
          '${profile.isCoded ? '\n\nThis is a coded channel; the key is included.' : ''}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        if (controller.status != null)
          FilledButton(onPressed: () => Navigator.pop(ctx, 'tune'), child: const Text('Save & tune in')),
      ],
    ),
  );
  if (choice == null) return;
  await controller.saveFavorite(profile);
  if (choice == 'tune') await controller.activateProfile(profile);
}
