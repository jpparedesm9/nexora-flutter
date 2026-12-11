// Port of the web client's speaking.test.ts (the browser's audio analyser has no counterpart here).
import 'package:fake_async/fake_async.dart';
import 'package:nexora_client/src/speaking.dart';
import 'package:test/test.dart';

class Setup {
  Setup(this.async) {
    final clock = async.getClock(DateTime.utc(2026));
    final start = clock.now();
    detector = SpeakingDetector(
      level: () => level,
      muted: () => muted,
      onChange: (on) => changes.add((at: clock.now().difference(start), on: on)),
      now: clock.now,
    );
  }

  final FakeAsync async;
  late final SpeakingDetector detector;
  double level = 0;
  bool muted = false;
  final changes = <({Duration at, bool on})>[];

  List<bool> get states => [for (final change in changes) change.on];
  void samples(int n) => async.elapse(Duration(milliseconds: n * 100));
}

void run(void Function(Setup t) body) => fakeAsync((async) => body(Setup(async)));

void main() {
  test('reports speaking on and off with hysteresis', () {
    run((t) {
      t.detector.start();
      t.level = 0.5; // one loud sample is a click, not speech
      t.samples(1);
      t.level = 0.039;
      t.samples(5);
      t.level = 0.5;
      t.samples(1);
      expect(t.states, isEmpty);
      t.level = 0.04;
      t.samples(1);
      expect(t.states, [true]);

      t.level = 0.02; // not below 0.02: still speaking
      t.samples(30);
      t.level = 0.019;
      t.samples(7);
      t.level = 0.025; // the 800 ms start again
      t.samples(1);
      t.level = 0.019;
      t.samples(7);
      expect(t.states, [true]);
      t.samples(1);
      expect(t.states, [true, false]);
      t.samples(30);
      expect(t.states, [true, false]);
    });
  });

  test('measures the 800 ms by the clock, so late timers do not stretch them', () {
    run((t) {
      t.detector.start();
      t.level = 0.5;
      t.samples(2);
      t.level = 0.01;
      t.async.elapseBlocking(const Duration(milliseconds: 900)); // an app held back: the next sample comes late
      t.samples(1);
      expect(t.states, [true, false]);
      t.detector.stop();
    });
  });

  test('is silent while muted', () {
    run((t) {
      t.muted = true;
      t.level = 0.5;
      t.detector.start();
      t.samples(30);
      expect(t.states, isEmpty);

      t.muted = false;
      t.samples(2);
      expect(t.states, [true]);
      t.muted = true; // off at the next sample, without waiting the 800 ms
      t.samples(1);
      expect(t.states, [true, false]);
      t.samples(30);
      expect(t.states, [true, false]);

      t.muted = false; // two loud samples again
      t.samples(1);
      expect(t.states, [true, false]);
      t.samples(1);
      expect(t.states, [true, false, true]);
    });
  });

  test('reports off when stopped while on, releases its timer and can start again', () {
    run((t) {
      t.detector.stop(); // never started
      t.detector.start();
      t.detector.start(); // one timer only
      expect(t.async.periodicTimerCount, 1);
      t.level = 0.5;
      t.samples(2);

      t.detector.stop();
      expect(t.states, [true, false]);
      expect(t.async.periodicTimerCount, 0);
      t.detector.stop();
      t.samples(10);
      expect(t.states, [true, false]);

      t.detector.start();
      t.samples(1);
      expect(t.states, [true, false]);
      t.samples(1);
      expect(t.states, [true, false, true]);
      t.detector.stop();
    });
  });

  test('changes at most five times a second, never holding back an off', () {
    run((t) {
      t.level = 0.5;
      t.detector.start();
      for (var i = 0; i < 20; i++) {
        t.muted = false;
        t.samples(2);
        t.muted = true;
        t.samples(1);
      }
      for (final change in t.changes) {
        final within = t.changes.where((c) => c.at >= change.at && c.at < change.at + const Duration(seconds: 1));
        expect(within.length, lessThanOrEqualTo(5));
      }
      expect(t.changes.length, greaterThan(10));
      expect(t.states, [for (var i = 0; i < t.changes.length; i++) i.isEven]);
      expect(t.states.last, isFalse);
      t.detector.stop();
    });
  });

  test('uses the thresholds of the device it runs on', () {
    fakeAsync((async) {
      var level = 0.0;
      final reports = <bool>[];
      final detector = SpeakingDetector(
        level: () => level,
        onChange: reports.add,
        now: async.getClock(DateTime.utc(2026)).now,
        thresholds: const SpeakingThresholds(on: 0.2, off: 0.1),
      )..start();
      level = 0.19;
      async.elapse(const Duration(seconds: 1));
      expect(reports, isEmpty);
      level = 0.2;
      async.elapse(const Duration(milliseconds: 200));
      expect(reports, [true]);
      level = 0.09;
      async.elapse(const Duration(seconds: 1));
      expect(reports, [true, false]);
      detector.stop();
    });
  });
}
