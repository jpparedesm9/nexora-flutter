import 'package:nexora_client/src/codecs.dart';
import 'package:test/test.dart';

typedef Codec = (String mime, String? fmtp);

(String, String?) of(Codec codec) => codec;

const vp8 = ('video/VP8', null);
const vp9 = ('video/VP9', 'profile-id=0');
const h264 = ('video/H264', 'profile-level-id=42e01f');
const av1 = ('video/AV1', null);
const rtx = ('video/rtx', null);

void main() {
  test('puts VP8 first and leaves AV1 out', () {
    expect(vp8First([h264, av1, vp8, rtx], [h264, av1, vp8, rtx], of), [vp8, h264, rtx]);
  });

  test('keeps only codecs that are both sent and received', () {
    const other = ('video/H264', 'profile-level-id=640c1f');
    expect(vp8First([vp9, h264, vp8], [vp8, other, vp9], of), [vp8, vp9]);
  });

  test('is empty without VP8', () {
    expect(vp8First([h264, vp9], [h264, vp9], of), isEmpty);
    expect(vp8First([vp8, h264], [h264], of), isEmpty);
  });
}
