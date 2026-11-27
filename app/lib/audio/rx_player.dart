import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';

import '../protocol/mulaw.dart';

/// Plays received voice. LoRa delivers 400 ms of audio per packet in bursts,
/// so playback waits for a short jitter buffer before starting each transmission.
class RxPlayer {
  static const int sampleRate = 8000;
  static const Duration prebuffer = Duration(milliseconds: 300);

  bool _ready = false;
  bool _playing = false;
  Timer? _startTimer;
  final _queue = <Int16List>[];

  Future<void> init() async {
    await FlutterPcmSound.setLogLevel(LogLevel.none);
    await FlutterPcmSound.setup(sampleRate: sampleRate, channelCount: 1);
    await FlutterPcmSound.setFeedThreshold(sampleRate ~/ 10);
    FlutterPcmSound.setFeedCallback((_) {});
    _ready = true;
  }

  /// Adds mu-law samples from the board.
  void addUlaw(Uint8List ulaw) {
    if (!_ready) return;
    final pcm = decodeToPcm16(ulaw);
    if (_playing) {
      _feed(pcm);
      return;
    }
    _queue.add(pcm);
    _startTimer ??= Timer(prebuffer, _beginPlayback);
  }

  /// Transmission finished: play whatever is still buffered right away.
  void endOfTransmission() {
    if (!_playing && _queue.isNotEmpty) _beginPlayback();
    _playing = false;
    _startTimer?.cancel();
    _startTimer = null;
  }

  void _beginPlayback() {
    _startTimer?.cancel();
    _startTimer = null;
    _playing = true;
    for (final chunk in _queue) {
      _feed(chunk);
    }
    _queue.clear();
  }

  void _feed(Int16List pcm) {
    FlutterPcmSound.feed(PcmArrayInt16(bytes: pcm.buffer.asByteData()));
  }

  Future<void> dispose() async {
    _startTimer?.cancel();
    await FlutterPcmSound.release();
  }
}
