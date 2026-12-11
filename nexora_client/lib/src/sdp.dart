// A small edit to the SDP WebRTC produced (the web client's sdp.ts). Lines keep their CRLF: a bare CR would make
// the room refuse the offer.

final _opusMap = RegExp(r'^a=rtpmap:(\d+) opus/', multiLine: true, caseSensitive: false);
final _fmtp = RegExp(r'^a=fmtp:(\d+) ([^\r\n]*)', multiLine: true);
final _fec = RegExp(r'^\s*useinbandfec=');
final _usedtx = RegExp(r'^\s*usedtx=');

/// Adds `usedtx=1` (Opus DTX: almost nothing is sent during silence) to every Opus `a=fmtp` line. Opus is recognised by
/// its `a=rtpmap`, or by `useinbandfec`, a parameter only Opus has.
String withDtx(String sdp) {
  final opus = {for (final match in _opusMap.allMatches(sdp)) match[1]};
  return sdp.replaceAllMapped(_fmtp, (match) {
    final type = match[1]!;
    final params = match[2]!.split(';');
    if (!opus.contains(type) && !params.any(_fec.hasMatch)) return match[0]!;
    if (params.any((p) => p.trim() == 'usedtx=1')) return match[0]!;
    final rest = params.where((p) => p.trim().isNotEmpty && !_usedtx.hasMatch(p));
    return 'a=fmtp:$type ${[...rest, 'usedtx=1'].join(';')}';
  });
}
