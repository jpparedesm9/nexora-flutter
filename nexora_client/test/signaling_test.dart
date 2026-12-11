// Port of the web client's signaling.test.ts, plus what a phone adds: a network that changes under the app.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:nexora_client/src/ports.dart';
import 'package:nexora_client/src/signaling.dart';
import 'package:nexora_client/src/state.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const token = 'eyJ-secret.participant-token';

const unreachable = (reason: LeftReason.error, code: ErrorCode.unreachable);
const tokenRejected = (reason: LeftReason.error, code: ErrorCode.tokenRejected);
const roomFull = (reason: LeftReason.error, code: ErrorCode.roomFull);

/// A Signaling with everything it reports written down.
class Harness {
  Harness({String server = 'https://meet.example.com', Probe? probe, OpenSocket? openSocket, double jitter = 0}) {
    signaling = Signaling(
      server: server,
      token: token,
      openSocket: openSocket ?? sockets.opener,
      probe: (url) {
        probed.add(url);
        return probe == null ? Future.value() : probe(url);
      },
      onMessage: (message) {
        messages.add(message);
        onMessage?.call(message);
      },
      onDown: () {
        downs++;
        onDown?.call();
      },
      onGone: (reason, code) {
        gone.add((reason: reason, code: code));
        onGone?.call();
      },
      random: () => jitter, // no jitter, unless a test says otherwise
    );
  }

  final sockets = FakeSockets();
  final messages = <Map<String, dynamic>>[];
  final gone = <({LeftReason reason, ErrorCode? code})>[];
  final probed = <Uri>[];
  int downs = 0;
  void Function(Map<String, dynamic>)? onMessage;
  void Function()? onDown;
  void Function()? onGone;
  late final Signaling signaling;

  FakeSocket get last => sockets.last;

  /// Started, open and welcomed.
  void join() {
    signaling.start();
    last
      ..open()
      ..receive(welcomeMessage());
  }

  /// Fails the current socket and waits for the next one.
  void failAndWait(FakeAsync async, int ms) {
    last.drop();
    async.elapse(Duration(milliseconds: ms));
  }
}

void wait(FakeAsync async, int ms) => async.elapse(Duration(milliseconds: ms));

void main() {
  test('sends the token only as a subprotocol, never in the URL', () {
    fakeAsync((async) {
      const cases = {
        'https://meet.example.com': 'wss://meet.example.com/v1/rooms/ws',
        'https://meet.example.com:8443/some/path?x=1': 'wss://meet.example.com:8443/v1/rooms/ws',
        'http://meet.example.com': 'wss://meet.example.com/v1/rooms/ws',
        'http://localhost:8787': 'ws://localhost:8787/v1/rooms/ws',
      };
      cases.forEach((server, url) {
        final t = Harness(server: server);
        expect(t.sockets.all, isEmpty);
        t.signaling.start();
        expect(t.last.url.toString(), url);
        expect(t.last.protocols, ['nexora.v1', token]);
        t.signaling.stop();
      });
    });
  });

  test('refuses a server address it cannot use', () {
    for (final server in ['', 'meet.example.com', 'localhost:8787', 'not a url', 'https://']) {
      expect(() => Harness(server: server), throwsFormatException, reason: server);
    }
  });

  test('starts only once', () {
    fakeAsync((async) {
      final t = Harness();
      t.signaling.start();
      t.signaling.start();
      expect(t.sockets.all, hasLength(1));
      t.signaling.stop();
    });
  });

  test("passes the room's messages on and sends the client's as JSON", () {
    fakeAsync((async) {
      final t = Harness();
      expect(t.signaling.send({'t': 'leave'}), isFalse);
      t.signaling.start();
      expect(t.signaling.send({'t': 'leave'}), isFalse);
      t.last
        ..open()
        ..receive(welcomeMessage());
      expect(t.messages, [welcomeMessage()]);
      expect(t.signaling.send({'t': 'hand', 'raised': true}), isTrue);
      expect(t.last.sent, ['{"t":"hand","raised":true}']);
      t.last.drop();
      expect(t.signaling.send({'t': 'leave'}), isFalse);
      expect(t.downs, 1);
      t.signaling.stop();
    });
  });

  test('pings every 20 s and reconnects when no pong arrives', () {
    fakeAsync((async) {
      final t = Harness()..join();
      final first = t.last;
      wait(async, 19999);
      expect(first.pings, 0);
      wait(async, 1);
      expect(first.pings, 1);
      first.receive('pong');
      expect(t.messages, hasLength(1));

      wait(async, 20000);
      expect(first.pings, 2);
      wait(async, 9999);
      expect(first.closeCalls, 0);
      wait(async, 1);
      // Not waiting for the close event of a dead socket.
      expect(first.closeCalls, 1);
      expect(t.downs, 1);
      wait(async, 500);
      expect(t.sockets.all, hasLength(2));

      // The heartbeat of the old socket is gone.
      wait(async, 20000);
      expect(first.pings, 2);
      t.signaling.stop();
    });
  });

  test('spreads the first retry over a second, so that a whole class cut at once does not come back at once', () {
    fakeAsync((async) {
      final t = Harness(jitter: 0.5)..join();
      t.last.drop();
      wait(async, 999);
      expect(t.sockets.all, hasLength(1));
      wait(async, 1);
      expect(t.sockets.all, hasLength(2));
      t.last.drop(); // later retries keep their delays
      wait(async, 999);
      expect(t.sockets.all, hasLength(2));
      wait(async, 1);
      expect(t.sockets.all, hasLength(3));
      t.signaling.stop();
    });
  });

  test('retries with backoff and gives up after 30 s as unreachable', () {
    fakeAsync((async) {
      final t = Harness()..join();
      t.last.drop();
      var count = 1;
      for (final delay in [500, 1000, 2000, 4000, 8000, 8000]) {
        wait(async, delay - 1);
        expect(t.sockets.all, hasLength(count));
        wait(async, 1);
        expect(t.sockets.all, hasLength(++count));
        t.last.drop();
      }
      // 23.5 s so far; the next retry would be at 31.5 s.
      wait(async, 6499);
      expect(t.gone, isEmpty);
      wait(async, 1);
      expect(t.gone, [unreachable]);
      expect(t.probed, isEmpty);
      expect(async.pendingTimers, isEmpty);
      wait(async, 60000);
      expect(t.sockets.all, hasLength(count));
      expect(t.signaling.send({'t': 'leave'}), isFalse);
    });
  });

  test('starts the backoff and the 30 s over after a welcome', () {
    fakeAsync((async) {
      final t = Harness()..join();
      t.failAndWait(async, 500);
      t.failAndWait(async, 1000);
      t.last
        ..open()
        ..receive(welcomeMessage(resumed: true));
      wait(async, 15000);
      t.last.receive('pong');
      t.last.drop();
      wait(async, 499);
      expect(t.sockets.all, hasLength(3));
      wait(async, 1);
      expect(t.sockets.all, hasLength(4));
      wait(async, 29000);
      expect(t.gone, isEmpty);
      wait(async, 500);
      expect(t.gone, [unreachable]);
      expect(t.last.closeCalls, 1);
    });
  });

  test('gives up after 30 s when the first connection never answers', () {
    fakeAsync((async) {
      final t = Harness();
      t.signaling.start();
      wait(async, 30000);
      expect(t.gone, [unreachable]);
      expect(t.last.closeCalls, 1);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('retries an attempt that is not welcomed within 10 s', () {
    final reaches = <void Function(Harness)>[
      (_) {}, // hung while connecting
      (t) => t.last.open(), // open, never welcomed
    ];
    for (final reach in reaches) {
      fakeAsync((async) {
        final t = Harness()..join();
        t.failAndWait(async, 500);
        final hung = t.last;
        reach(t);
        wait(async, 9999);
        expect(hung.closeCalls, 0);
        wait(async, 1);
        expect(hung.closeCalls, 1);
        expect(t.downs, 2);
        wait(async, 1000); // the second wait of the backoff: it counted as a failure
        expect(t.sockets.all, hasLength(3));
        t.signaling.stop();
        expect(async.pendingTimers, isEmpty);
      });
    }
  });

  test('keeps a socket welcomed in time', () {
    fakeAsync((async) {
      final t = Harness();
      t.signaling.start();
      t.last.open();
      wait(async, 9999);
      t.last.receive(welcomeMessage());
      wait(async, 10000);
      expect(t.last.closeCalls, 0);
      expect(t.sockets.all, hasLength(1));
      t.signaling.stop();
    });
  });

  test('gives up after 3 failures when it was never welcomed, and says the token was refused', () {
    const cases = {
      'https://meet.example.com': 'https://meet.example.com/health',
      'http://localhost:8787': 'http://localhost:8787/health',
    };
    cases.forEach((server, health) {
      fakeAsync((async) {
        final t = Harness(server: server);
        t.signaling.start();
        t.failAndWait(async, 500);
        t.failAndWait(async, 1000);
        expect(t.probed, isEmpty);
        t.failAndWait(async, 0);
        expect([for (final url in t.probed) url.toString()], [health]);
        expect(t.gone, [tokenRejected]);
        // The third failure is not followed by a retry, so it is not reported as down.
        expect(t.downs, 2);
        expect(async.pendingTimers, isEmpty);
        wait(async, 60000);
        expect(t.sockets.all, hasLength(3));
      });
    });
  });

  test('says unreachable when the health check fails too', () {
    final probes = <Probe>[
      (_) => Future.error(StateError('offline')),
      (_) => throw StateError('blocked'),
    ];
    for (final probe in probes) {
      fakeAsync((async) {
        final t = Harness(probe: probe);
        t.signaling.start();
        t.failAndWait(async, 500);
        t.failAndWait(async, 1000);
        t.failAndWait(async, 0);
        expect(t.gone, [unreachable]);
      });
    }
  });

  test('reports gone once when the health check answers after the 30 s', () {
    fakeAsync((async) {
      final answer = Completer<void>();
      final t = Harness(probe: (_) => answer.future);
      t.signaling.start();
      t.failAndWait(async, 500);
      t.failAndWait(async, 1000);
      t.failAndWait(async, 30000);
      expect(t.gone, [unreachable]);
      answer.complete();
      async.flushMicrotasks();
      expect(t.gone, [unreachable]);
    });
  });

  test('does not retry after closed', () {
    fakeAsync((async) {
      final t = Harness()..join();
      final socket = t.last;
      final order = <Object?>[];
      t.onMessage = (message) {
        order.add(message['t']);
        t.signaling.stop(); // a client that stops while handling it still hears it is gone
      };
      t.onGone = () => order.add('gone');
      socket.receive({'t': 'closed', 'reason': 'kicked'});
      expect(order, ['closed', 'gone']);
      expect(t.gone, [(reason: LeftReason.kicked, code: null)]);
      expect(socket.closeCalls, 1);
      expect(async.pendingTimers, isEmpty);

      socket.receive(welcomeMessage());
      socket.drop(1000);
      wait(async, 60000);
      expect(t.sockets.all, hasLength(1));
      expect(t.messages, hasLength(2)); // the welcome and `closed`
      expect(t.downs, 0);
      expect(t.gone, hasLength(1));
      expect(t.signaling.send({'t': 'leave'}), isFalse);
    });
  });

  test('reports gone even if the listener of closed throws', () {
    fakeAsync((async) {
      final t = Harness()..join();
      t.onMessage = (_) => throw StateError('listener');
      expect(() => t.last.receive({'t': 'closed', 'reason': 'ended'}), throwsStateError);
      expect(t.gone, [(reason: LeftReason.ended, code: null)]);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('reports a full room and does not retry', () {
    fakeAsync((async) {
      final t = Harness();
      t.signaling.start();
      t.last
        ..open()
        ..receive({'t': 'error', 'code': 'NOT_ALLOWED', 'message': 'the room is full'})
        ..drop(1008);
      expect(t.gone, [roomFull]);
      expect(t.downs, 0);
      expect(async.pendingTimers, isEmpty);
      wait(async, 60000);
      expect(t.sockets.all, hasLength(1));
    });
  });

  test('reports a full room when a return finds the seat taken', () {
    fakeAsync((async) {
      final t = Harness()..join();
      t.failAndWait(async, 500);
      t.last
        ..open()
        ..receive({'t': 'error', 'code': 'NOT_ALLOWED', 'message': 'the room is full'})
        ..drop(1008);
      expect(t.gone, [roomFull]);
    });
  });

  test('reconnects after a 1008 that is not a full room', () {
    fakeAsync((async) {
      // Over the connection budget: the person was welcomed and may come back.
      final t = Harness()..join();
      t.last.receive({'t': 'error', 'code': 'RATE_LIMITED', 'message': 'too many messages'});
      t.last.drop(1008);
      wait(async, 500);
      expect(t.sockets.all, hasLength(2));
      // And an error of the previous socket does not count for this one.
      t.last.drop(1008);
      wait(async, 1000);
      expect(t.sockets.all, hasLength(3));
      expect(t.gone, isEmpty);
      t.signaling.stop();
    });
  });

  test('ignores what is not a message of the room', () {
    fakeAsync((async) {
      final t = Harness()..join();
      for (final data in ['{not json', '', 'null', '3', '"text"', '[]', '{}', '{"t":1}']) {
        t.last.receive(data);
      }
      expect(t.messages, hasLength(1));
      expect(t.gone, isEmpty);
      t.signaling.stop();
    });
  });

  test('ignores events of a socket it already replaced', () {
    fakeAsync((async) {
      final t = Harness()..join();
      final old = t.last;
      wait(async, 30000); // no pong
      wait(async, 500);
      t.last
        ..open()
        ..receive(welcomeMessage(resumed: true));
      expect(t.sockets.all, hasLength(2));

      old.open();
      old.receive({'t': 'closed', 'reason': 'replaced'});
      old.receive('pong');
      old.drop(1008);
      expect(t.messages, hasLength(2));
      expect(t.downs, 1);
      expect(t.gone, isEmpty);
      expect(t.signaling.send({'t': 'leave'}), isTrue);
      expect(t.last.sent, hasLength(1));
      t.signaling.stop();
    });
  });

  test('does nothing more after stop', () {
    final reaches = <void Function(Harness, FakeAsync)>[
      (t, _) => t.signaling.start(),
      (t, async) {
        t.join();
        wait(async, 20000); // a ping waiting for its pong
      },
      (t, _) {
        t.signaling.start();
        t.last.drop(); // a retry pending
      },
    ];
    for (final reach in reaches) {
      fakeAsync((async) {
        final t = Harness();
        reach(t, async);
        final socket = t.last;
        final downs = t.downs;
        final messages = t.messages.length;
        t.signaling.stop();
        t.signaling.stop();
        expect(async.pendingTimers, isEmpty);
        socket.open();
        socket.receive(welcomeMessage());
        socket.drop();
        t.signaling.start();
        wait(async, 60000);
        expect(t.sockets.all, hasLength(1));
        expect(socket.closeCalls, lessThanOrEqualTo(1));
        expect(t.downs, downs);
        expect(t.messages, hasLength(messages));
        expect(t.gone, isEmpty);
        expect(t.signaling.send({'t': 'leave'}), isFalse);
      });
    }
  });

  test('can be stopped while it reports it is down', () {
    fakeAsync((async) {
      final t = Harness()..join();
      t.onDown = t.signaling.stop;
      t.last.drop();
      expect(async.pendingTimers, isEmpty);
      wait(async, 60000);
      expect(t.sockets.all, hasLength(1));
    });
  });

  test('ignores the health check once stopped', () {
    fakeAsync((async) {
      final t = Harness();
      t.signaling.start();
      t.failAndWait(async, 500);
      t.failAndWait(async, 1000);
      t.last.drop();
      t.signaling.stop();
      wait(async, 60000);
      expect(t.gone, isEmpty);
    });
  });

  test('never lets out an error that quotes the token', () {
    fakeAsync((async) {
      var attempts = 0;
      final t = Harness(openSocket: (url, protocols, events) {
        attempts++;
        throw ArgumentError('the subprotocol ${protocols[1]} is invalid');
      });
      expect(t.signaling.start, returnsNormally);
      wait(async, 1500);
      expect(attempts, 3);
      expect(t.gone, [tokenRejected]);
      expect('${t.gone}${t.probed}', isNot(contains(token)));
    });
  });

  group('when the network changes', () {
    test('reconnects at once, and never holds two sockets', () {
      fakeAsync((async) {
        final t = Harness();
        t.signaling.reconnectNow(); // before start: nothing
        expect(t.sockets.all, isEmpty);
        t.signaling.start();
        t.signaling.reconnectNow(); // before the first welcome
        expect(t.sockets.all, hasLength(2));
        expect(t.sockets.all.first.closed, isTrue);
        expect(t.downs, 0); // it never was in the room
        t.last
          ..open()
          ..receive(welcomeMessage());
        t.last.drop(); // a retry is now pending
        t.signaling.reconnectNow();
        expect(t.sockets.all, hasLength(3)); // no waiting
        async.elapse(const Duration(seconds: 3));
        expect(t.sockets.all, hasLength(3)); // the pending retry was cancelled
        t.signaling.stop();
        t.signaling.reconnectNow();
        expect(t.sockets.all, hasLength(3));
      });
    });

    test('says it is down, and the 30 s do not start over', () {
      fakeAsync((async) {
        final t = Harness()..join();
        t.signaling.reconnectNow();
        expect(t.downs, 1);
        wait(async, 20000);
        t.signaling.reconnectNow();
        wait(async, 9999);
        expect(t.gone, isEmpty);
        wait(async, 1);
        expect(t.gone, [unreachable]);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('forgets a health check asked on the old network', () {
      fakeAsync((async) {
        final answer = Completer<void>();
        final t = Harness(probe: (_) => answer.future);
        t.signaling.start();
        t.failAndWait(async, 500);
        t.failAndWait(async, 1000);
        t.last.drop(); // asks
        t.signaling.reconnectNow();
        answer.complete();
        async.flushMicrotasks();
        expect(t.gone, isEmpty);
        t.last
          ..open()
          ..receive(welcomeMessage());
        expect(t.messages, hasLength(1));
        t.signaling.stop();
      });
    });

    test('can be stopped while it reports it is down', () {
      fakeAsync((async) {
        final t = Harness()..join();
        t.onDown = t.signaling.stop;
        t.signaling.reconnectNow();
        expect(t.sockets.all, hasLength(1));
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
