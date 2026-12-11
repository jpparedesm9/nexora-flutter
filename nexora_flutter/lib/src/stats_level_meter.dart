// How loud the microphone is, from the statistics of the connection that sends it: a phone has no audio analyser at
// hand. Statistics are asked for, not pushed, so they are read on a timer and the last reading is given.
import 'dart:async';

import 'package:nexora_client/nexora_client.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

class StatsLevelMeter implements LevelMeter {
  StatsLevelMeter(this._read, {Duration every = const Duration(milliseconds: 100)}) {
    _timer = Timer.periodic(every, (_) => unawaited(_sample()));
  }

  /// A read still out after this many turns leaves nothing worth saying about now.
  static const _staleAfter = 2;

  /// One still out after this many is not coming: the connection it asked about was closed under it.
  static const _lostAfter = 20;

  final Future<List<StatsReport>> Function() _read;
  late final Timer _timer;
  double _level = 0;
  bool _reading = false;
  int _waited = 0;
  int _latest = 0;

  /// Between 0 and 1; 0 until there is a reading, and while the next one is late.
  @override
  double level() => _level;

  @override
  void close() => _timer.cancel();

  Future<void> _sample() async {
    if (_reading) {
      // A slow phone must not pile reads up.
      _waited++;
      if (_waited >= _staleAfter) _level = 0;
      if (_waited < _lostAfter) return;
    }
    _reading = true;
    _waited = 0;
    final mine = ++_latest;
    double level;
    try {
      level = _levelIn(await _read());
    } catch (_) {
      level = 0;
    }
    if (mine != _latest) return; // given up on
    _level = level;
    _reading = false;
  }
}

double _levelIn(List<StatsReport> reports) {
  for (final report in reports) {
    if (report.type != 'media-source' || report.values['kind'] != 'audio') continue;
    final level = report.values['audioLevel'];
    if (level is num) return level.toDouble();
  }
  return 0;
}
