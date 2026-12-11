// Port of the web client's receiver.test.ts: answers, connections and the tracks they hand over.
import 'dart:async';

import 'package:nexora_client/src/ports.dart';
import 'package:nexora_client/src/receiver.dart';
import 'package:test/test.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

import 'fakes.dart';

const failed = RTCPeerConnectionState.RTCPeerConnectionStateFailed;
const disconnected = RTCPeerConnectionState.RTCPeerConnectionStateDisconnected;

const ops = ['setRemoteDescription', 'createAnswer', 'setLocalDescription'];

class Setup {
  Setup({List<Object?> Function()? iceServers, void Function(Receiver)? onBroken, void Function()? onTrack}) {
    receiver = Receiver(
      send: (message) {
        if (!connected) return false;
        sent.add(message);
        return true;
      },
      iceServers: iceServers ?? () => const [],
      createPeerConnection: peers.create,
      onTrack: (trackId, video) {
        events.add((trackId, video?.track.id));
        answersAtEvent.add(sent.length);
        if (video == null) {
          live.remove(trackId);
        } else {
          live[trackId] = video;
        }
        onTrack?.call();
      },
      onBroken: () {
        broken++;
        onBroken?.call(receiver);
      },
    );
  }

  final peers = FakePeers();
  final sent = <Map<String, dynamic>>[];

  /// What `onTrack` told, in order: the room's track id and the phone's track (null: gone).
  final events = <(String, String?)>[];
  final answersAtEvent = <int>[];

  /// The videos handed over and not taken away.
  final live = <String, RemoteVideo>{};
  bool connected = true;
  int broken = 0;
  late final Receiver receiver;

  List<Object?> get answered => [for (final message in sent) message['offerId']];
}

/// Lets every pending future run.
Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('answers with the offerId, and again without re-applying when the room resends it', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1'));
    await t.receiver.onOffer(offerMessage('o1'));
    expect(t.sent.map((m) => (m['t'], m['offerId'])), [('answer', 'o1'), ('answer', 'o1')]);
    expect(t.sent.map((m) => m['reqId']).toSet(), hasLength(2));
    expect(t.peers.all.single.ops.where((o) => o == 'setRemoteDescription'), hasLength(1));
    expect(t.broken, 0);
  });

  test('creates the connection with the ICE servers of the moment and answers every section', () async {
    var turn = 0;
    final t = Setup(iceServers: () => [{'urls': 'stun:turn-${++turn}.example.org'}]);
    expect(t.receiver.alive, isFalse);

    await t.receiver.onOffer(offerMessage('o1', mids: ['0', '1'], newSession: true));

    expect(t.peers.all.single.configuration, {
      'iceServers': [{'urls': 'stun:turn-1.example.org'}],
      'bundlePolicy': 'max-bundle',
      'sdpSemantics': 'unified-plan',
    });
    expect(t.sent.single['sdp'], allOf(contains('a=mid:0'), contains('a=mid:1')));
    expect(t.sent.single['reqId'], startsWith('ans-'));
    expect(t.receiver.alive, isTrue);

    await t.receiver.onOffer(offerMessage('o2', mids: ['2']));
    expect(t.peers.all, hasLength(1));
  });

  test('breaks the connection when the room refuses one of its answers', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    await t.receiver.onOffer(offerMessage('o2'));
    final [first, second] = [for (final message in t.sent) message['reqId'] as String];

    t.receiver.refused('ans-unknown');
    expect(t.broken, 0);
    t.receiver.refused(second);
    expect(t.broken, 1);
    expect(t.receiver.alive, isFalse);
    t.receiver.refused(first); // the same connection: reported once
    expect(t.broken, 1);

    // An error for an answer of a replaced connection does not break the new one.
    t.receiver.reset();
    await t.receiver.onOffer(offerMessage('o3', newSession: true));
    t.receiver.refused(second);
    expect(t.broken, 1);
    expect(t.receiver.alive, isTrue);
  });

  test('processes two quick offers one after the other', () async {
    final t = Setup();
    final gate = t.peers.hold('createAnswer');

    final first = t.receiver.onOffer(offerMessage('o1', newSession: true));
    final second = t.receiver.onOffer(offerMessage('o2'));
    await gate.reached;
    await flush();
    expect(t.peers.last.ops, ['setRemoteDescription', 'createAnswer']);

    gate.release();
    await Future.wait([first, second]);
    expect(t.peers.last.ops, [...ops, ...ops]);
    expect(t.answered, ['o1', 'o2']);
  });

  test('opens a new connection on newSession', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    final old = t.peers.last;

    await t.receiver.onOffer(offerMessage('o2', newSession: true));

    expect(t.peers.all, hasLength(2));
    expect(old.closeCalls, 1);
    // The replaced connection is of no interest any more.
    old.emit(failed);
    expect(t.broken, 0);
  });

  for (final op in ops) {
    test('does not answer an offer once reset (during $op)', () async {
      for (final settle in ['release', 'fail', 'never']) {
        final t = Setup();
        final gate = t.peers.hold(op);
        final stale = t.receiver.onOffer(offerMessage('o1', newSession: true));
        final queued = t.receiver.onOffer(offerMessage('o2'));
        await gate.reached;

        t.receiver.reset();
        if (settle == 'release') gate.release();
        if (settle == 'fail') gate.fail();
        await Future.wait([stale, queued]);
        await flush();

        expect(t.sent, isEmpty, reason: settle);
        expect(t.broken, 0, reason: settle);
        expect(t.peers.all, hasLength(1), reason: settle);
        expect(t.peers.last.closeCalls, 1, reason: settle);
        expect(t.receiver.alive, isFalse, reason: settle);

        // The queue goes on: the room's next offer is answered on a new connection.
        await t.receiver.onOffer(offerMessage('o3', newSession: true));
        expect(t.answered, ['o3'], reason: settle);
      }
    });
  }

  test('does nothing after close', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    final gate = t.peers.hold('createAnswer');
    final pending = t.receiver.onOffer(offerMessage('o2'));
    await gate.reached;
    t.sent.clear();

    t.receiver.close();
    gate.release();
    await pending;
    await t.receiver.onOffer(offerMessage('o3', newSession: true));

    expect(t.sent, isEmpty);
    expect(t.peers.all, hasLength(1));
    expect(t.peers.last.closeCalls, 1);
    expect(t.receiver.alive, isFalse);
  });

  test('reports a failed connection once, and replaces it before the next offer', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    final broken = t.peers.last;

    broken.emit(disconnected);
    expect(t.broken, 0);
    expect(t.receiver.alive, isTrue);
    broken.emit(failed);
    broken.emit(failed);
    expect(t.broken, 1);
    expect(t.receiver.alive, isFalse);

    // Even without newSession.
    await t.receiver.onOffer(offerMessage('o2'));
    expect(t.peers.all, hasLength(2));
    expect(broken.closeCalls, 1);
    expect(t.answered.last, 'o2');
    expect(t.broken, 1);
  });

  for (final op in ops) {
    test('reports a negotiation failing in $op once and answers nothing', () async {
      final t = Setup();
      final gate = t.peers.hold(op);
      final done = t.receiver.onOffer(offerMessage('o1', newSession: true));
      await gate.reached;
      gate.fail();
      await done;
      t.peers.last.emit(failed);

      expect(t.broken, 1);
      expect(t.sent, isEmpty);
      expect(t.receiver.alive, isFalse);

      // The same offer sent again goes on a new connection.
      await t.receiver.onOffer(offerMessage('o1', newSession: true));
      expect(t.peers.all, hasLength(2));
      expect(t.answered, ['o1']);
      expect(t.broken, 1);
    });
  }

  test('lets the caller reset from onBroken, with an offer queued behind', () async {
    final t = Setup(onBroken: (receiver) => receiver.reset());
    final gate = t.peers.hold('createAnswer');
    final first = t.receiver.onOffer(offerMessage('o1', newSession: true));
    final second = t.receiver.onOffer(offerMessage('o2'));
    await gate.reached;
    gate.fail();
    await Future.wait([first, second]);

    expect(t.sent, isEmpty);
    expect(t.peers.all, hasLength(1));
  });

  test('does not retry a lost answer, and answers again when the room resends the offer', () async {
    final t = Setup()..connected = false;
    final first = offerMessage('o1', newSession: true);
    await t.receiver.onOffer(first);

    t.connected = true;
    await flush();
    expect(t.sent, isEmpty);

    // Same offerId, newSession still true: the connection stays and the SDP is not applied twice.
    t.peers.last.ops.clear();
    await t.receiver.onOffer(first);
    expect(t.answered, ['o1']);
    expect(t.peers.last.ops, isEmpty);
    expect(t.peers.all, hasLength(1));
  });

  test('applies an offer once when it is resent while still being applied', () async {
    final t = Setup();
    final gate = t.peers.hold('setRemoteDescription');
    final first = t.receiver.onOffer(offerMessage('o1', newSession: true));
    final again = t.receiver.onOffer(offerMessage('o1', newSession: true));
    await gate.reached;
    gate.release();
    await Future.wait([first, again]);

    expect(t.peers.all, hasLength(1));
    expect(t.peers.last.ops, ops);
    expect(t.answered, ['o1', 'o1']);
  });

  for (final op in ops) {
    test('does not answer when the connection fails during $op', () async {
      final t = Setup();
      final gate = t.peers.hold(op);
      final done = t.receiver.onOffer(offerMessage('o1', newSession: true));
      await gate.reached;
      t.peers.last.emit(failed);
      gate.release();
      await done;

      expect(t.broken, 1);
      expect(t.sent, isEmpty);
      expect(t.peers.last.ops.last, op); // nothing more is asked of it
    });
  }

  test('reports a connection that cannot be created, and tries again with the next offer', () async {
    final t = Setup();
    t.peers.failCreate = true;
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    expect(t.broken, 1);
    expect(t.sent, isEmpty);

    t.peers.failCreate = false;
    await t.receiver.onOffer(offerMessage('o2', newSession: true));
    expect(t.answered, ['o2']);
  });

  test('keeps a renewed connection open until the room offers again', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    final old = t.peers.last;

    t.receiver.renew();
    expect(t.receiver.alive, isFalse);
    expect(old.closeCalls, 0);

    await t.receiver.onOffer(offerMessage('o2', newSession: true));
    expect(old.closeCalls, 1);
    expect(t.peers.all, hasLength(2));
    expect(t.answered, ['o1', 'o2']);
  });

  test('closes a renewed connection on leaving, even if no offer came', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', newSession: true));
    t.receiver.renew();
    t.receiver.renew(); // the network changed again: it is still the one to close
    expect(t.peers.all.single.closeCalls, 0);

    t.receiver.close();
    await flush();
    expect(t.peers.all.single.closeCalls, 1);
  });

  test('hands over each track an offer names, by its mid, once it is answered', () async {
    final t = Setup();
    final offer = offerMessage('o1', tracks: {'0': 'cam-ana', '1': 'scr-bo'}, newSession: true);
    await t.receiver.onOffer(offer);

    expect(t.events, [('cam-ana', 'rtc-0'), ('scr-bo', 'rtc-1')]);
    expect(t.live['cam-ana']?.stream?.id, 'stream-0');
    expect(t.live['scr-bo']?.stream?.id, 'stream-1');
    expect(t.answersAtEvent, everyElement(1));

    await t.receiver.onOffer(offer); // the room sends it again
    expect(t.events, hasLength(2));
  });

  test('an offer that adds a track keeps the ones before', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));
    await t.receiver.onOffer(offerMessage('o2', tracks: {'1': 'cam-bo'}));

    expect(t.events, [('cam-ana', 'rtc-0'), ('cam-bo', 'rtc-1')]);
    expect(t.live.keys, ['cam-ana', 'cam-bo']);
  });

  test('a mid used again takes away the old track and hands over the new one', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));
    await t.receiver.onOffer(offerMessage('o2', tracks: {'0': 'cam-bo'}));

    expect(t.events, [('cam-ana', 'rtc-0'), ('cam-ana', null), ('cam-bo', 'rtc-0')]);
  });

  test('takes away every track when the connection is dropped', () async {
    for (final how in ['reset', 'close', 'newSession']) {
      final t = Setup();
      await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana', '1': 'cam-bo'}, newSession: true));
      t.events.clear();

      if (how == 'reset') t.receiver.reset();
      if (how == 'close') t.receiver.close();
      if (how == 'newSession') {
        await t.receiver.onOffer(offerMessage('o2', tracks: {'0': 'cam-cy'}, newSession: true));
      }

      expect(t.events.take(2), [('cam-ana', null), ('cam-bo', null)], reason: how);
      expect(t.live.keys, how == 'newSession' ? ['cam-cy'] : <String>[], reason: how);
    }
  });

  test('takes the tracks away at once when renewed, with the old connection still open', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));

    t.receiver.renew();

    expect(t.live, isEmpty);
    expect(t.peers.last.closeCalls, 0);
  });

  test('never hands over a removed track, also if a later offer names it', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));

    t.receiver.remove(['cam-ana', 'cam-bo']);
    expect(t.live, isEmpty);

    await t.receiver.onOffer(offerMessage('o2', tracks: {'1': 'cam-bo'}));
    await t.receiver.onOffer(offerMessage('o3', tracks: {'2': 'cam-ana'}));
    await t.receiver.onOffer(offerMessage('o4', tracks: {'0': 'cam-ana'}, newSession: true));
    expect(t.live, isEmpty);
    expect(t.answered, ['o1', 'o2', 'o3', 'o4']);
  });

  test('hands over again a forgotten track that a later offer brings', () async {
    final t = Setup();
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));

    t.receiver.forget(['cam-ana']);
    expect(t.live, isEmpty);

    await t.receiver.onOffer(offerMessage('o2', tracks: {'1': 'cam-ana'}));
    expect(t.live.keys, ['cam-ana']);
  });

  test('does not hand over a track forgotten while its offer was being answered', () async {
    final t = Setup();
    final gate = t.peers.hold('createAnswer');
    final done = t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));
    await gate.reached;

    t.receiver.forget(['cam-ana']);
    gate.release();
    await done;

    expect(t.answered, ['o1']);
    expect(t.live, isEmpty);
  });

  test('what onTrack throws does not cost the answer', () async {
    final t = Setup(onTrack: () => throw StateError('the app failed'));
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana', '1': 'cam-bo'}, newSession: true));

    expect(t.answered, ['o1']);
    expect(t.events, hasLength(2));
    expect(t.broken, 0);
  });

  test('hands the stream over when the phone tells of it after the track', () async {
    final t = Setup()..peers.lateTracks = true;
    await t.receiver.onOffer(offerMessage('o1', tracks: {'0': 'cam-ana'}, newSession: true));
    expect(t.live['cam-ana']?.stream, isNull);

    t.peers.last.fireTracks();

    expect(t.live['cam-ana']?.stream?.id, 'stream-0');
  });

  test('closes a connection that arrives after a reset, and answers nothing on it', () async {
    final t = Setup();
    final creating = t.peers.creating = Completer<void>();
    final done = t.receiver.onOffer(offerMessage('o1', newSession: true));
    await flush();
    t.receiver.reset();
    t.peers.creating = null;
    creating.complete();
    await done;

    expect(t.peers.last.closeCalls, 1);
    expect(t.sent, isEmpty);
    expect(t.receiver.alive, isFalse);
  });
}
