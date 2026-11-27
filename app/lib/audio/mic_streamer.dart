import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

import '../protocol/mulaw.dart';
import 'decimator.dart';

/// Captures the phone mic and emits 8 kHz mu-law chunks (20 ms each).
///
/// Records at 16 kHz (supported on every Android device) and downsamples to 8 kHz
/// through a proper anti-alias filter (see [Decimator]).
class MicStreamer {
  static const int captureRate = 16000;
  static const int chunkSamples = 160; // 20 ms at 8 kHz

  final _recorder = AudioRecorder();
  final _decimator = Decimator();
  StreamSubscription<Uint8List>? _sub;
  final _pending = <int>[];

  Future<bool> ensurePermission() => _recorder.hasPermission();

  Future<void> start(void Function(Uint8List ulawChunk) onChunk) async {
    await stop();
    _pending.clear();
    _decimator.reset();
    final stream = await _recorder.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: captureRate,
      numChannels: 1,
      autoGain: true,
      noiseSuppress: true,
      echoCancel: false,
    ));
    _sub = stream.listen((bytes) => _handle(bytes, onChunk));
  }

  void _handle(Uint8List bytes, void Function(Uint8List) onChunk) {
    final data = ByteData.sublistView(bytes);
    final pcm = Int16List(bytes.length ~/ 2);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = data.getInt16(i * 2, Endian.little);
    }
    for (final s in _decimator.process(pcm)) {
      _pending.add(mulawEncode(s));
    }
    while (_pending.length >= chunkSamples) {
      onChunk(Uint8List.fromList(_pending.sublist(0, chunkSamples)));
      _pending.removeRange(0, chunkSamples);
    }
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    if (await _recorder.isRecording()) await _recorder.stop();
  }

  Future<void> dispose() async {
    await stop();
    await _recorder.dispose();
  }
}
