// Who is speaking: each client measures its own microphone and tells the room only when it starts or stops
// (the Nexora protocol, `speaking`; the web client's speaking.ts). Nothing here logs.
import 'dart:async';

const _sampleEvery = Duration(milliseconds: 100);
const _onSamples = 2;
/// By the clock: timers of an app held back come late.
const _offAfter = Duration(milliseconds: 800);
const _maxChangesPerSecond = 5;

/// A level of at least [on], twice in a row, is speech; under [off] for 800 ms it is over. In between nothing changes.
/// The scale is that of whoever measures the level; the defaults are the web client's.
final class SpeakingThresholds {
  const SpeakingThresholds({this.on = 0.04, this.off = 0.02});

  final double on;
  final double off;
}

class SpeakingDetector {
  SpeakingDetector({
    required this._level,
    required this._onChange,
    this._muted,
    required this._now,
    this._thresholds = const SpeakingThresholds(),
  });

  final double Function() _level;
  final void Function(bool on) _onChange;

  /// While true nothing is speech; going muted reports off at the next sample.
  final bool Function()? _muted;
  final DateTime Function() _now;
  final SpeakingThresholds _thresholds;

  Timer? _timer;
  bool _speaking = false;

  /// Loud samples in a row while not speaking.
  int _loud = 0;

  /// While speaking, when the level was last not under the off threshold.
  late DateTime _heardAt;
  List<DateTime> _changes = [];

  void start() => _timer ??= Timer.periodic(_sampleEvery, (_) => _sample());

  /// Reports off if it was speaking.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _loud = 0;
    if (_speaking) _report(false);
  }

  void _report(bool speaking) {
    _speaking = speaking;
    _loud = 0;
    _changes.add(_now());
    _onChange(speaking);
  }

  void _sample() {
    if (_muted?.call() ?? false) {
      _loud = 0;
      if (_speaking) _report(false);
      return;
    }
    final level = _level();
    if (_speaking) {
      if (level >= _thresholds.off) {
        _heardAt = _now();
      } else if (_now().difference(_heardAt) >= _offAfter) {
        _report(false);
      }
      return;
    }
    _loud = level >= _thresholds.on ? _loud + 1 : 0;
    if (_loud < _onSamples) return;
    final now = _now();
    _changes = [
      for (final at in _changes)
        if (now.difference(at) < const Duration(seconds: 1)) at,
    ];
    // Room for this "on" and its "off", so that an off never has to wait.
    if (_changes.length > _maxChangesPerSecond - 2) return;
    _heardAt = now;
    _report(true);
  }
}
