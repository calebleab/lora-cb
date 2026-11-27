import 'dart:math';
import 'dart:typed_data';

/// Turns 16 kHz mic audio into clean 8 kHz audio for Codec2:
///  1. DC / rumble blocker (one-pole high-pass, ~80 Hz)
///  2. 31-tap windowed-sinc low-pass at 3.6 kHz (anti-alias), keeping every second sample.
/// The old 2-sample average let 4-8 kHz hiss fold back into the voice band.
class Decimator {
  static const int _taps = 31;
  static const double _cutoffHz = 3600;
  static const double _inputRate = 16000;
  static const double _hpCoeff = 0.969; // ~80 Hz at 16 kHz

  static final Float64List _coeffs = _design();

  final Float64List _history = Float64List(_taps);
  int _pos = 0;
  bool _keepNext = true;
  double _hpPrevIn = 0;
  double _hpPrevOut = 0;

  static Float64List _design() {
    final c = Float64List(_taps);
    final fc = _cutoffHz / _inputRate;
    const mid = (_taps - 1) / 2;
    var sum = 0.0;
    for (var i = 0; i < _taps; i++) {
      final n = i - mid;
      final sinc = n == 0 ? 2 * fc : sin(2 * pi * fc * n) / (pi * n);
      final hamming = 0.54 - 0.46 * cos(2 * pi * i / (_taps - 1));
      c[i] = sinc * hamming;
      sum += c[i];
    }
    for (var i = 0; i < _taps; i++) {
      c[i] /= sum; // unity gain at DC
    }
    return c;
  }

  /// Feeds 16 kHz samples; returns the 8 kHz output they produce.
  List<int> process(Int16List input) {
    final out = <int>[];
    for (final s in input) {
      // High-pass: y[n] = x[n] - x[n-1] + a*y[n-1]
      final hp = s - _hpPrevIn + _hpCoeff * _hpPrevOut;
      _hpPrevIn = s.toDouble();
      _hpPrevOut = hp;

      _history[_pos] = hp;
      _pos = (_pos + 1) % _taps;
      _keepNext = !_keepNext;
      if (_keepNext) continue; // only compute every second output sample

      var acc = 0.0;
      var idx = _pos;
      for (var i = 0; i < _taps; i++) {
        acc += _coeffs[i] * _history[idx];
        idx = (idx + 1) % _taps;
      }
      out.add(acc.round().clamp(-32768, 32767));
    }
    return out;
  }

  void reset() {
    _history.fillRange(0, _taps, 0);
    _pos = 0;
    _keepNext = true;
    _hpPrevIn = 0;
    _hpPrevOut = 0;
  }
}
