import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'channel_profile.dart';

/// Saved channel profiles, kept on the phone.
class FavoritesStore {
  static const _key = 'favorites_v1';

  Future<List<ChannelProfile>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => ChannelProfile.fromJson(e as Map<String, dynamic>)).toList();
    } on Object {
      return []; // corrupt store: start empty rather than crash
    }
  }

  Future<void> save(List<ChannelProfile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(profiles.map((p) => p.toJson()).toList()));
  }
}
