// Port of the `withDtx` cases of the web client's sdp.test.ts.
import 'package:nexora_client/src/sdp.dart';
import 'package:test/test.dart';

final offer = [
  'v=0',
  'm=audio 9 UDP/TLS/RTP/SAVPF 111 63',
  'a=mid:0',
  'a=rtpmap:111 opus/48000/2',
  'a=fmtp:111 minptime=10;useinbandfec=1',
  'a=rtpmap:63 red/48000/2',
  'a=fmtp:63 111/111',
  'm=video 9 UDP/TLS/RTP/SAVPF 96 98',
  'a=mid:1',
  'a=rtpmap:96 VP8/90000',
  'a=rtpmap:98 VP9/90000',
  'a=fmtp:98 profile-id=0',
  '',
].join('\r\n');

void main() {
  test('adds usedtx=1 to an Opus fmtp', () {
    expect(withDtx('a=fmtp:111 minptime=10;useinbandfec=1\r\n'),
        'a=fmtp:111 minptime=10;useinbandfec=1;usedtx=1\r\n');
  });

  test('touches only Opus, keeps CRLF and adds no bare CR', () {
    final out = withDtx(offer);
    expect(out, contains('a=fmtp:111 minptime=10;useinbandfec=1;usedtx=1\r\n'));
    expect(out, contains('a=fmtp:63 111/111\r\n'));
    expect(out, contains('a=fmtp:98 profile-id=0\r\n'));
    expect(out.split('\r\n'), hasLength(offer.split('\r\n').length));
    expect(RegExp(r'\r(?!\n)').hasMatch(out), isFalse);
  });

  test('finds Opus by its rtpmap and turns usedtx=0 into 1', () {
    const sdp = 'a=rtpmap:109 opus/48000/2\r\na=fmtp:109 usedtx=0;stereo=0\r\n';
    expect(withDtx(sdp), 'a=rtpmap:109 opus/48000/2\r\na=fmtp:109 stereo=0;usedtx=1\r\n');
  });

  test('is idempotent', () {
    expect(withDtx(withDtx(offer)), withDtx(offer));
  });
}
