// The low camera layer must stay near its cap (the Nexora protocol, "Publicar"): an encoder may ignore the cap of layer
// c with detailed pictures, and the SFU forwards all of it to whoever asked for the thumbnail. The rule is that of
// `watchLowLayer` in the web client's publisher.ts. Pure: whoever publishes reads the statistics and applies the
// scale.
import 'package:webrtc_interface/webrtc_interface.dart';

/// `scaleResolutionDownBy` of layer c, in order. It never goes back up, and the layer is never turned off: with c
/// missing the SFU may send every thumbnail viewer a costlier layer.
const lowLayerScales = [6, 8];

/// What layer c may send over its cap before something is done.
const _tolerance = 1.3;

/// Readings in a row over the limit that call for the next scale.
const _readings = 5;

final class LowLayerWatch {
  LowLayerWatch({required this.limitKbps});

  /// The nominal cap of layer c.
  final int limitKbps;

  int? _bytes;
  DateTime? _at;
  int _over = 0;
  int _step = 0;

  /// Nothing more to ask for.
  bool get done => _step >= lowLayerScales.length;

  /// One reading a second of the bytes layer c has sent so far; null when there is none. Gives the scale to apply now,
  /// if any.
  int? read(int? bytes, DateTime at) {
    final before = _bytes, beforeAt = _at;
    _bytes = bytes;
    _at = bytes == null ? null : at;
    if (done) return null;
    final ms = beforeAt == null ? 0 : at.difference(beforeAt).inMilliseconds;
    // bits per millisecond are kbps
    final kbps = bytes != null && before != null && ms > 0 ? (bytes - before) * 8 / ms : 0;
    _over = kbps > limitKbps * _tolerance ? _over + 1 : 0;
    if (_over < _readings) return null;
    _over = 0;
    return lowLayerScales[_step++];
  }

  /// The phone would not take the scale just given. A refused one gives way to the next; the last one is given again.
  void refused() {
    if (done) _step--;
  }
}

/// The bytes layer c has sent, from the statistics of the connection that sends it; null without a reading.
int? lowLayerBytes(List<StatsReport> stats) {
  for (final report in stats) {
    if (report.type != 'outbound-rtp' || report.values['rid'] != 'c') continue;
    final bytes = report.values['bytesSent'];
    if (bytes is num) return bytes.toInt();
  }
  return null;
}
