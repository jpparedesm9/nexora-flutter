import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora_flutter/nexora_flutter.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

void main() {
  const tick = Duration(milliseconds: 100);

  test('reads the level of the microphone being sent', () {
    fakeAsync((async) {
      var level = 0.3;
      final meter = StatsLevelMeter(() async => [
            StatsReport('r', 'outbound-rtp', 0, {'kind': 'audio', 'audioLevel': 0.9}),
            StatsReport('v', 'media-source', 0, {'kind': 'video'}),
            StatsReport('s', 'media-source', 0, {'kind': 'audio', 'audioLevel': level}),
          ]);
      expect(meter.level(), 0);
      async.elapse(tick);
      expect(meter.level(), 0.3);
      level = 0;
      async.elapse(tick);
      expect(meter.level(), 0);
      meter.close();
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('goes silent when a read stalls, then gives it up for a new one', () {
    fakeAsync((async) {
      List<StatsReport> reading(double level) => [
            StatsReport('s', 'media-source', 0, {'kind': 'audio', 'audioLevel': level})
          ];
      final stalled = Completer<List<StatsReport>>();
      var reads = 0;
      final meter = StatsLevelMeter(() {
        reads++;
        if (reads == 2) return stalled.future;
        return Future.value(reading(reads == 1 ? 0.8 : 0.2));
      });
      async.elapse(tick);
      expect(meter.level(), 0.8);
      async.elapse(tick); // the second read starts, and never answers
      async.elapse(tick * 2);
      expect(meter.level(), 0, reason: 'an old reading says nothing about now');
      async.elapse(const Duration(seconds: 2));
      expect(meter.level(), 0.2);
      stalled.complete(reading(0.9)); // too late to mean anything
      async.flushMicrotasks();
      expect(meter.level(), 0.2);
      meter.close();
    });
  });

  test('reads silence when stats lack a level or fail, and never overlaps two reads', () {
    fakeAsync((async) {
      var reads = 0;
      final gate = Completer<List<StatsReport>>();
      final slow = StatsLevelMeter(() {
        reads++;
        return gate.future;
      });
      async.elapse(const Duration(seconds: 1));
      expect(reads, 1);
      expect(slow.level(), 0);
      slow.close();

      final failing = StatsLevelMeter(() async => throw StateError('gone'));
      async.elapse(tick * 3);
      expect(failing.level(), 0);
      failing.close();

      final empty = StatsLevelMeter(() async => [
            StatsReport('s', 'media-source', 0, {'kind': 'audio'})
          ]);
      async.elapse(tick * 3);
      expect(empty.level(), 0);
      empty.close();
    });
  });
}
