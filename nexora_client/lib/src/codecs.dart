// The order of video codecs a camera is offered with. Pure.

/// What `setCodecPreferences` is given: VP8 first, without AV1 (the SFU does not respect its layers) and only codecs
/// the device both sends and receives, as the web client does (`prefer` in the web client's publisher.ts: some
/// implementations refuse the whole list otherwise). Empty without VP8: the device then keeps its own order.
List<T> vp8First<T>(List<T> sends, List<T> receives, (String mime, String? fmtp) Function(T) of) {
  bool same(T a, T b) {
    final (mimeA, fmtpA) = of(a);
    final (mimeB, fmtpB) = of(b);
    return mimeA.toLowerCase() == mimeB.toLowerCase() && (fmtpA ?? '') == (fmtpB ?? '');
  }

  bool named(T codec, String mime) => of(codec).$1.toLowerCase() == mime;

  final usable = sends.where((s) => !named(s, 'video/av1') && receives.any((r) => same(s, r))).toList();
  final first = usable.where((c) => named(c, 'video/vp8')).toList();
  if (first.isEmpty) return [];
  return [...first, ...usable.where((c) => !named(c, 'video/vp8'))];
}
