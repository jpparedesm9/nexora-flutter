import 'package:nexora_client/src/low_layer.dart';
import 'package:test/test.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

/// Feeds a reading a second at [kbps] and tells what each one asked for.
class Feed {
  Feed(this.watch);

  final LowLayerWatch watch;
  DateTime at = DateTime.utc(2026);
  int bytes = 0;

  int? next(int kbps) {
    at = at.add(const Duration(seconds: 1));
    bytes += kbps * 1000 ~/ 8;
    return watch.read(bytes, at);
  }

  int? missing() {
    at = at.add(const Duration(seconds: 1));
    return watch.read(null, at);
  }

  List<int?> many(int count, int kbps) => [for (var i = 0; i < count; i++) next(kbps)];
}

void main() {
  test('five readings in a row over 1.3 times the cap give 6, five more give 8, then it is done', () {
    final feed = Feed(LowLayerWatch(limitKbps: 150));
    expect(feed.next(196), isNull); // the first one has nothing to compare with
    expect(feed.many(5, 196), [null, null, null, null, 6]);
    expect(feed.watch.done, isFalse);
    expect(feed.many(5, 196), [null, null, null, null, 8]);
    expect(feed.watch.done, isTrue);
    expect(feed.many(12, 400), everyElement(isNull));
  });

  test('a low layer at 1.3 times its cap is left alone', () {
    final feed = Feed(LowLayerWatch(limitKbps: 150));
    expect(feed.many(30, 195), everyElement(isNull));
  });

  test('a reading under the limit starts the count again', () {
    final feed = Feed(LowLayerWatch(limitKbps: 150));
    feed.next(196);
    expect(feed.many(4, 196), everyElement(isNull));
    expect(feed.next(100), isNull);
    expect(feed.many(5, 196), [null, null, null, null, 6]);
  });

  test('a missing reading starts the count again', () {
    final feed = Feed(LowLayerWatch(limitKbps: 150));
    feed.next(196);
    expect(feed.many(4, 196), everyElement(isNull));
    expect(feed.missing(), isNull);
    expect(feed.next(196), isNull); // nothing to compare with
    expect(feed.many(5, 196), [null, null, null, null, 6]);
  });

  test('the last scale is given again when the phone would not take it', () {
    final feed = Feed(LowLayerWatch(limitKbps: 150));
    feed.next(196);
    feed.many(5, 196);
    expect(feed.many(5, 196).last, 8);
    feed.watch.refused();
    expect(feed.watch.done, isFalse);
    expect(feed.many(5, 196).last, 8);
    expect(feed.watch.done, isTrue);
  });

  test('lowLayerBytes reads layer c only', () {
    StatsReport report(String type, Map<String, Object?> values) => StatsReport('id', type, 0, values);
    expect(
      lowLayerBytes([
        report('outbound-rtp', {'rid': 'a', 'bytesSent': 900}),
        report('inbound-rtp', {'rid': 'c', 'bytesSent': 7}),
        report('outbound-rtp', {'rid': 'c', 'bytesSent': 120}),
        report('outbound-rtp', {'kind': 'audio', 'bytesSent': 30}),
      ]),
      120,
    );
    expect(lowLayerBytes([report('outbound-rtp', {'rid': 'a', 'bytesSent': 900})]), isNull);
    expect(lowLayerBytes([report('outbound-rtp', {'rid': 'c'})]), isNull);
    expect(lowLayerBytes(const []), isNull);
  });
}
