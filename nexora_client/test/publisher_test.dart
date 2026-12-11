// The sending side, for the microphone and the camera: the cases of the web client's publisher.test.ts that apply
// to them, and what a phone adds (a network that changes, a microphone and a camera that must be let go).
import 'package:fake_async/fake_async.dart';
import 'package:nexora_client/src/publisher.dart';
import 'package:nexora_client/src/state.dart';
import 'package:test/test.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

import 'fakes.dart';

const failed = RTCPeerConnectionState.RTCPeerConnectionStateFailed;
const connected = RTCPeerConnectionState.RTCPeerConnectionStateConnected;

const audio = MediaKind.audio;
const camera = MediaKind.camera;
const video = RTCRtpMediaType.RTCRtpMediaTypeVideo;

const second = Duration(seconds: 1);
const millisecond = Duration(milliseconds: 1);

class Harness {
  Harness(this.async) {
    publisher = Publisher(
      send: (message) {
        if (!online) return false;
        sent.add(message);
        return true;
      },
      iceServers: () => const [],
      createPeerConnection: peers.create,
      now: async.getClock(DateTime.utc(2026)).now,
      cameraPolicy: () => policy,
      videoCodecs: _codecs,
      onDropped: (kind, code) => dropped.add((kind, code)),
    );
  }

  final FakeAsync async;
  final peers = FakePeers();
  final sent = <Map<String, dynamic>>[];
  final dropped = <(MediaKind, PublishFailure?)>[];
  bool online = true;
  MediaPolicy policy = legacyMediaPolicy;

  /// The phone cannot say which codecs it has.
  bool codecsFail = false;
  int _microphones = 0;
  int _cameras = 0;
  late final Publisher publisher;

  FakeMicrophone microphone() => FakeMicrophone(++_microphones);
  FakeCamera cam() => FakeCamera(++_cameras);

  Future<({List<RTCRtpCodecCapability> sends, List<RTCRtpCodecCapability> receives})> _codecs() async {
    if (codecsFail) throw StateError('no codecs');
    final all = [
      for (final mime in ['video/H264', 'video/AV1', 'video/VP8']) RTCRtpCodecCapability(mimeType: mime, clockRate: 90000),
    ];
    return (sends: all, receives: all);
  }

  /// The sender of the last connection.
  FakeSender get sender => peers.last.transceivers_.last.sender;

  /// The section of [kind] on the last connection.
  FakeTransceiver section(MediaKind kind) =>
      peers.last.transceivers_.lastWhere((t) => (t.kind == video) == (kind == camera));

  List<Object?> get types => [for (final message in sent) message['t']];
  List<Map<String, dynamic>> ofType(String t) => [
        for (final message in sent)
          if (message['t'] == t) message,
      ];

  void flush([Duration by = Duration.zero]) {
    async.elapse(by);
    async.flushMicrotasks();
  }

  /// The room's `published` for the last message that waits for one.
  void answer() {
    flush();
    final request = sent.lastWhere((m) => m['t'] == 'publish' || m['t'] == 'restart');
    publisher.onPublished(published(request));
    flush();
  }

  Map<String, dynamic> published(Map<String, dynamic> request) => {
        't': 'published',
        'reqId': request['reqId'],
        'sdp': 'v=0\r\nanswer\r\n',
        'tracks': [
          if (request['t'] == 'publish')
            for (final track in request['tracks'] as List)
              {'trackId': track['kind'] == 'audio' ? 't-mic' : 't-cam', 'mid': track['mid'], 'kind': track['kind']},
        ],
      };

  /// Turns the microphone on and lets the room confirm it.
  FakeMicrophone publish() {
    final mic = microphone();
    publisher.enable(audio, mic);
    answer();
    return mic;
  }

  /// Microphone and camera on, in one offer, confirmed by the room.
  (FakeMicrophone, FakeCamera) publishBoth() {
    final mic = microphone();
    final lens = cam();
    publisher.enable(audio, mic);
    publisher.enable(camera, lens);
    answer();
    return (mic, lens);
  }

  void emit(RTCPeerConnectionState state) {
    peers.last.emit(state);
    flush();
  }

  void refuse(Map<String, dynamic> request, String code) {
    publisher.onError(request['reqId'] as String, code);
    flush();
  }
}

void run(void Function(Harness t) body) => fakeAsync((async) {
      final t = Harness(async);
      body(t);
      t.publisher.close();
      t.flush();
    });

/// What a future ended in: 'done', a [PublishFailure] or 'pending'.
Object Function() outcome(Future<void> future) {
  Object result = 'pending';
  future.then<void>((_) {
    result = 'done';
  }, onError: (Object e) {
    result = (e as PublishException).code;
  });
  return () => result;
}

void main() {
  test('publishes the microphone with DTX under its mid', () {
    run((t) {
      t.publisher.enable(audio, t.microphone());
      t.flush();
      expect(t.sent.single['t'], 'publish');
      expect(t.sent.single['reqId'], startsWith('pub-'));
      expect(t.sent.single['tracks'], [
        {'mid': '0', 'kind': 'audio'}
      ]);
      expect(t.sent.single['sdp'], contains('usedtx=1'));
      expect(t.peers.all.single.configuration,
          {'iceServers': <Object>[], 'bundlePolicy': 'max-bundle', 'sdpSemantics': 'unified-plan'});
    });
  });

  test('is done, and knows its track id, once the room confirms', () {
    run((t) {
      final result = outcome(t.publisher.enable(audio, t.microphone()));
      t.flush();
      expect(result(), 'pending');
      expect(t.publisher.enabled(audio), isTrue);
      expect(t.publisher.trackId(audio), isNull);
      t.answer();
      expect(result(), 'done');
      expect(t.publisher.trackId(audio), 't-mic');
      expect(t.publisher.alive, isTrue);
      expect(t.peers.last.remote?.sdp, 'v=0\r\nanswer\r\n');
      expect(t.types, ['publish']); // the room takes a new track as unmuted
    });
  });

  test('mutes without republishing, lets the microphone go, and takes a new one to unmute', () {
    run((t) {
      final first = t.publish();
      t.publisher.disable(audio);
      t.flush();
      expect(t.sender.track, isNull);
      expect(first.released, isTrue);
      expect(t.publisher.enabled(audio), isFalse);
      expect(t.sent.last, containsPair('muted', true));
      final next = t.microphone();
      final result = outcome(t.publisher.enable(audio, next));
      t.flush();
      expect(result(), 'done');
      expect(t.sender.track, same(next.track));
      expect(t.sent.last, containsPair('muted', false));
      expect(t.ofType('publish'), hasLength(1));
      expect(next.released, isFalse);
    });
  });

  test('stops sending altogether while muted, and sends again when opened', () {
    run((t) {
      t.publish();
      expect(t.sender.sending, isTrue);
      t.publisher.disable(audio);
      t.flush();
      expect(t.sender.sending, isFalse);
      t.publisher.enable(audio, t.microphone());
      t.flush();
      expect(t.sender.sending, isTrue);
    });
  });

  test('ends up sending when it is opened again before muting is done', () {
    run((t) {
      t.publish();
      t.publisher.disable(audio);
      t.publisher.enable(audio, t.microphone());
      t.flush();
      expect(t.sender.sending, isTrue);
    });
  });

  test('does not send when it was muted before the room confirmed', () {
    run((t) {
      t.publisher.enable(audio, t.microphone());
      t.flush();
      t.publisher.disable(audio);
      t.answer();
      expect(t.sender.sending, isFalse);
    });
  });

  test('tells the room it is muted if it was muted before the room confirmed', () {
    run((t) {
      final mic = t.microphone();
      t.publisher.enable(audio, mic);
      t.flush();
      t.publisher.disable(audio);
      t.flush();
      expect(t.types, ['publish']);
      expect(mic.released, isTrue);
      t.answer();
      expect(t.sent.last, allOf(containsPair('t', 'muted'), containsPair('muted', true)));
    });
  });

  test('keeps repeated muting within the rate the room allows, and ends on the last state', () {
    run((t) {
      t.publish();
      for (var i = 0; i < 10; i++) {
        t.publisher.disable(audio);
        t.flush();
        t.publisher.enable(audio, t.microphone());
        t.flush();
      }
      t.publisher.disable(audio);
      t.flush();
      expect(t.ofType('muted').length, lessThanOrEqualTo(2));
      t.flush(const Duration(seconds: 3));
      expect(t.ofType('muted').length, lessThanOrEqualTo(4));
      expect(t.ofType('muted').last['muted'], isTrue);
    });
  });

  test('says muted again when the room was too busy to hear it', () {
    run((t) {
      t.publish();
      t.publisher.disable(audio);
      t.flush();
      t.refuse(t.sent.last, 'RATE_LIMITED');
      expect(t.ofType('muted'), hasLength(1));
      t.flush(second);
      expect(t.ofType('muted'), hasLength(2));
      expect(t.sent.last['muted'], isTrue);
    });
  });

  test('stays muted when the room will not open the microphone', () {
    run((t) {
      t.publish();
      t.publisher.disable(audio);
      t.flush(const Duration(seconds: 2));
      final mic = t.microphone();
      t.publisher.enable(audio, mic);
      t.flush();
      t.refuse(t.sent.last, 'NOT_ALLOWED');
      expect(t.dropped, [(audio, PublishFailure.notAllowed)]);
      expect(t.publisher.enabled(audio), isFalse);
      expect(t.sender.track, isNull);
      expect(mic.released, isTrue);
    });
  });

  test('gives the microphone up when the room does not allow publishing it', () {
    run((t) {
      final mic = t.microphone();
      final result = outcome(t.publisher.enable(audio, mic));
      t.flush();
      t.refuse(t.sent.single, 'NOT_ALLOWED');
      expect(result(), PublishFailure.notAllowed);
      expect(mic.released, isTrue);
      expect(t.publisher.enabled(audio), isFalse);
      t.flush(const Duration(seconds: 5));
      expect(t.types, ['publish']); // nothing reached the media server: there is nothing to reset
      expect(t.peers.last.closeCalls, 1);
    });
  });

  test('asks again, a second later, when the room was too busy to publish', () {
    run((t) {
      final mic = t.microphone();
      final result = outcome(t.publisher.enable(audio, mic));
      t.flush();
      t.refuse(t.sent.single, 'RATE_LIMITED');
      expect(t.sent, hasLength(1));
      t.flush(second);
      expect(t.types, ['publish', 'publish']);
      expect(mic.released, isFalse);
      t.answer();
      expect(result(), 'done');
    });
  });

  test('drops the microphone when the media server fails, and reports it', () {
    run((t) {
      final mic = t.microphone();
      final result = outcome(t.publisher.enable(audio, mic));
      t.flush();
      t.refuse(t.sent.single, 'MEDIA_UNAVAILABLE');
      expect(result(), PublishFailure.mediaUnavailable);
      expect(mic.released, isTrue);
      // What the media server may hold of it goes too.
      expect(t.types, ['publish', 'reset']);
      expect(t.sent.last, allOf(containsPair('publish', true), containsPair('receive', false)));
    });
  });

  test('gives up when the room does not answer in 15 s', () {
    run((t) {
      final result = outcome(t.publisher.enable(audio, t.microphone()));
      t.flush(const Duration(seconds: 15) - millisecond);
      expect(result(), 'pending');
      t.flush(millisecond);
      expect(result(), PublishFailure.noAnswer);
    });
  });

  test('publishes after the socket is back if it was down', () {
    run((t) {
      t.online = false;
      final mic = t.microphone();
      final result = outcome(t.publisher.enable(audio, mic));
      t.flush(const Duration(seconds: 5));
      expect(t.sent, isEmpty);
      expect(mic.released, isFalse);
      t.online = true;
      t.publisher.resume();
      t.answer();
      expect(t.ofType('publish'), hasLength(1));
      expect(result(), 'done');
    });
  });

  test('publishes again on a new connection after a reset, and ignores the answer of before', () {
    run((t) {
      final mic = t.microphone();
      t.publisher.enable(audio, mic);
      t.flush();
      final stale = t.sent.single;
      t.publisher.reset();
      t.publisher.onPublished(t.published(stale));
      t.flush();
      expect(t.publisher.trackId(audio), isNull);
      expect(t.types, ['publish', 'publish']); // the caller sent its own reset
      expect(t.peers.all, hasLength(2));
      expect(t.peers.all.first.closeCalls, 1);
      expect(mic.released, isFalse);
      t.answer();
      expect(t.publisher.trackId(audio), 't-mic');
    });
  });

  test('reset does not wait for a connection that no longer answers', () {
    run((t) {
      t.peers.hold('createOffer'); // never settles
      t.publisher.enable(audio, t.microphone());
      t.flush();
      t.publisher.reset();
      t.flush();
      expect(t.types, ['publish']);
      expect(t.peers.all, hasLength(2));
    });
  });

  test('forgets the refusal of a reset the caller has since replaced', () {
    run((t) {
      t.publish();
      t.publisher.restartIce();
      t.flush();
      t.refuse(t.sent.last, 'MEDIA_UNAVAILABLE');
      final own = t.ofType('reset').single;
      t.publisher.reset();
      t.answer();
      final count = t.sent.length;
      t.refuse(own, 'RATE_LIMITED');
      t.flush(const Duration(seconds: 3));
      expect(t.sent, hasLength(count));
    });
  });

  test('lets the track go when the room removes it, and starts clean the next time', () {
    run((t) {
      final mic = t.publish();
      t.publisher.forget(['t-mic']);
      t.flush();
      expect(t.dropped, [(audio, null)]);
      expect(mic.released, isTrue);
      expect(t.publisher.enabled(audio), isFalse);
      expect(t.publisher.trackId(audio), isNull);
      expect(t.types, ['publish']);
      t.publisher.enable(audio, t.microphone());
      t.answer();
      expect(t.types, ['publish', 'reset', 'publish']);
      expect(t.publisher.trackId(audio), 't-mic');
    });
  });

  test('restarts ICE with the option flutter_webrtc reads', () {
    run((t) {
      t.publish();
      t.publisher.restartIce();
      t.flush();
      expect(t.peers.last.offerConstraints.last, {
        'mandatory': {'IceRestart': true},
        'optional': <Object>[],
      });
      expect(t.peers.last.iceRestarts, 1);
      expect(t.sent.last['t'], 'restart');
      expect(t.sent.last['sdp'], contains('usedtx=1'));
      t.answer();
      expect(t.peers.all, hasLength(1));
    });
  });

  test('publishes on a new connection when the room refuses the restart', () {
    run((t) {
      t.publish();
      t.publisher.restartIce();
      t.flush();
      t.publisher.onError(t.sent.last['reqId'] as String, 'MEDIA_UNAVAILABLE');
      t.flush(const Duration(seconds: 2));
      expect(t.types.skip(2), ['reset', 'publish']);
      expect(t.peers.all, hasLength(2));
    });
  });

  test('sends again, once the socket is back, a restart that could not go out', () {
    run((t) {
      t.publish();
      t.online = false;
      t.publisher.restartIce();
      t.flush();
      expect(t.types, ['publish']);
      t.online = true;
      t.publisher.resume();
      t.flush();
      // The room hears again what it may have missed, and then the restart.
      expect(t.types, ['publish', 'muted', 'restart']);
      expect(t.sent[1]['muted'], isFalse);
      expect(t.peers.all, hasLength(1));
    });
  });

  test('restarts ICE when the connection fails, and keeps it if that works', () {
    run((t) {
      t.publish();
      t.emit(failed);
      expect(t.sent.last['t'], 'restart');
      expect(t.publisher.alive, isFalse);
      t.answer();
      t.emit(connected);
      t.flush(const Duration(seconds: 30));
      expect(t.peers.all, hasLength(1));
      expect(t.publisher.alive, isTrue);
      expect(t.types, ['publish', 'restart']);
    });
  });

  test('replaces a connection that does not recover in 10 s', () {
    run((t) {
      t.publish();
      t.emit(failed);
      t.flush(const Duration(seconds: 10) - millisecond);
      expect(t.peers.all, hasLength(1));
      t.flush(millisecond);
      expect(t.types, ['publish', 'restart', 'reset', 'publish']);
      expect(t.peers.all, hasLength(2));
    });
  });

  test('waits longer after each connection that fails, and gives the microphone up after the fifth', () {
    run((t) {
      final mic = t.publish();
      final waits = [0, 7500, 15000, 30000];
      for (var i = 0; i < waits.length; i++) {
        t.emit(failed);
        t.answer(); // the restart
        t.flush(const Duration(seconds: 10) - millisecond);
        expect(t.peers.all, hasLength(i + 1));
        t.flush(millisecond);
        if (waits[i] > 0) {
          t.flush(Duration(milliseconds: waits[i]) - millisecond);
          expect(t.peers.all, hasLength(i + 1), reason: 'failure ${i + 1}');
          t.flush(millisecond);
        }
        expect(t.peers.all, hasLength(i + 2), reason: 'failure ${i + 1}');
        t.answer(); // the new publish
      }
      t.emit(failed);
      t.answer();
      t.flush(const Duration(seconds: 10));
      expect(t.dropped, [(audio, PublishFailure.connectionFailed)]);
      expect(mic.released, isTrue);
      expect(t.publisher.enabled(audio), isFalse);
      expect(t.sent.last['t'], 'reset');
      expect(t.peers.all, hasLength(5));
    });
  });

  test('counts failures from zero again after connecting', () {
    run((t) {
      t.publish();
      for (var i = 0; i < 6; i++) {
        t.emit(failed);
        t.answer();
        t.flush(const Duration(seconds: 10)); // replaced at once, every time
        expect(t.peers.all, hasLength(i + 2));
        t.answer();
        t.emit(connected);
      }
      expect(t.dropped, isEmpty);
    });
  });

  test('close lets the microphone go and sends nothing', () {
    fakeAsync((async) {
      final t = Harness(async);
      final mic = t.publish();
      final count = t.sent.length;
      t.publisher.close();
      t.publisher.close();
      t.flush(const Duration(minutes: 1));
      expect(mic.released, isTrue);
      expect(t.peers.last.closeCalls, 1);
      expect(t.sent, hasLength(count));
      expect(async.pendingTimers, isEmpty);

      final late = t.microphone();
      final result = outcome(t.publisher.enable(audio, late));
      t.flush();
      expect(result(), PublishFailure.closed);
      expect(late.released, isTrue);
    });
  });

  test('close tells whoever was still waiting', () {
    run((t) {
      final mic = t.microphone();
      final result = outcome(t.publisher.enable(audio, mic));
      t.flush();
      t.publisher.close();
      t.flush();
      expect(result(), PublishFailure.closed);
      expect(mic.released, isTrue);
    });
  });

  group('camera', () {
    test('publishes the camera with three layers and VP8 first', () {
      run((t) {
        final lens = t.cam();
        t.publisher.enable(camera, lens);
        t.flush();
        expect(t.sent.single['tracks'], [
          {'mid': '0', 'kind': 'camera'}
        ]);
        final section = t.peers.last.transceivers_.single;
        expect(section.kind, video);
        expect(section.init!.direction, TransceiverDirection.SendOnly);
        expect(section.init!.streams, [lens.stream]);
        final layers = section.init!.sendEncodings!;
        expect([for (final layer in layers) layer.rid], ['a', 'b', 'c']);
        expect([for (final layer in layers) layer.maxBitrate], [1200000, 400000, 150000]);
        expect([for (final layer in layers) layer.scaleResolutionDownBy], [1, 2, 4]);
        expect([for (final layer in layers) layer.maxFramerate], [null, null, null]);
        expect([for (final codec in section.codecPreferences!) codec.mimeType], ['video/VP8', 'video/H264']);
        expect(t.publisher.sender(camera), isNull); // not published yet
        t.answer();
        expect(t.publisher.trackId(camera), 't-cam');
        expect(t.publisher.owns('t-cam'), isTrue);
        expect(t.publisher.owns('t-mic'), isFalse);
        expect(t.publisher.sender(camera), same(section.sender));
        expect(section.sender.track, same(lens.track));
      });
    });

    test('follows the layers and the frame rate of the policy of the meeting', () {
      run((t) {
        t.policy = const MediaPolicy(
          layers: {
            Rid.a: MediaLayer(kbps: 900, scale: 1),
            Rid.b: MediaLayer(kbps: 300, scale: 2),
            Rid.c: MediaLayer(kbps: 100, scale: 4),
          },
          minHeightA: 540,
          minHeightB: 240,
          videoBudgetKbps: 1500,
          maxCameras: 4,
          raise: MediaRaise.each,
          maxFps: 15,
        );
        t.publisher.enable(camera, t.cam());
        t.flush();
        final layers = t.section(camera).init!.sendEncodings!;
        expect([for (final layer in layers) layer.maxBitrate], [900000, 300000, 100000]);
        expect([for (final layer in layers) layer.maxFramerate], [15, 15, 15]);
      });
    });

    test('camera and microphone wanted together go in one offer, the camera first', () {
      run((t) {
        t.publisher.enable(audio, t.microphone());
        t.publisher.enable(camera, t.cam());
        t.flush();
        expect(t.peers.all.single.ops,
            ['addTransceiver:video', 'setCodecPreferences', 'addTransceiver:audio', 'createOffer', 'setLocalDescription']);
        expect(t.sent.single['tracks'], [
          {'mid': '0', 'kind': 'camera'},
          {'mid': '1', 'kind': 'audio'},
        ]);
        t.answer();
        expect(t.publisher.trackId(camera), 't-cam');
        expect(t.publisher.trackId(audio), 't-mic');
        expect(t.types, ['publish']);
      });
    });

    test('a camera turned on later joins the connection that carries the microphone', () {
      run((t) {
        final mic = t.publish();
        final result = outcome(t.publisher.enable(camera, t.cam()));
        t.answer();
        expect(result(), 'done');
        expect(t.peers.all, hasLength(1));
        expect(t.types, ['publish', 'publish']);
        expect(t.sent.last['tracks'], [
          {'mid': '1', 'kind': 'camera'}
        ]);
        // The microphone never stopped.
        expect(t.section(audio).sender.track, same(mic.track));
        expect(t.section(audio).sender.sending, isTrue);
        expect(mic.released, isFalse);
        expect(t.publisher.trackId(audio), 't-mic');
        expect(t.publisher.trackId(camera), 't-cam');
      });
    });

    test('turning the camera off empties its sender, tells the room and releases it; the microphone goes on', () {
      run((t) {
        final (mic, lens) = t.publishBoth();
        t.publisher.disable(camera);
        t.flush();
        expect(t.section(camera).sender.track, isNull);
        expect(t.section(camera).sender.sending, isFalse);
        expect(lens.released, isTrue);
        expect(t.publisher.enabled(camera), isFalse);
        expect(t.sent.last, {'t': 'muted', 'reqId': t.sent.last['reqId'], 'trackId': 't-cam', 'muted': true});
        expect(t.section(audio).sender.track, same(mic.track));
        expect(t.section(audio).sender.sending, isTrue);
        expect(mic.released, isFalse);
        expect(t.publisher.enabled(audio), isTrue);
      });
    });

    test('turning it on again uses the same section', () {
      run((t) {
        t.publishBoth();
        t.publisher.disable(camera);
        t.flush(const Duration(seconds: 2));
        final next = t.cam();
        final result = outcome(t.publisher.enable(camera, next));
        t.flush();
        expect(result(), 'done');
        expect(t.ofType('publish'), hasLength(1));
        expect(t.sent.last, allOf(containsPair('trackId', 't-cam'), containsPair('muted', false)));
        expect(t.section(camera).sender.track, same(next.track));
        expect(t.section(camera).sender.sending, isTrue);
        expect(next.released, isFalse);
      });
    });

    test('a refused camera replaces the connection and the microphone is published again', () {
      run((t) {
        final mic = t.publish();
        final lens = t.cam();
        final result = outcome(t.publisher.enable(camera, lens));
        t.flush();
        t.refuse(t.sent.last, 'NOT_ALLOWED');
        expect(result(), PublishFailure.notAllowed);
        expect(lens.released, isTrue);
        expect(t.publisher.enabled(camera), isFalse);
        t.flush(const Duration(seconds: 2));
        // The offer cannot be taken back, so the connection goes, and with it what the room held of it.
        expect(t.types, ['publish', 'publish', 'reset', 'publish']);
        expect(t.ofType('reset').single, allOf(containsPair('publish', true), containsPair('receive', false)));
        expect(t.sent.last['tracks'], [
          {'mid': '0', 'kind': 'audio'}
        ]);
        expect(t.peers.all, hasLength(2));
        expect(mic.released, isFalse);
        t.answer();
        expect(t.publisher.trackId(audio), 't-mic');
        expect(t.sender.track, same(mic.track));
        expect(t.dropped, isEmpty);
      });
    });

    test('a camera the room removed is dropped without touching the microphone', () {
      run((t) {
        final (mic, lens) = t.publishBoth();
        t.publisher.forget(['t-cam']);
        t.flush();
        expect(t.dropped, [(camera, null)]);
        expect(lens.released, isTrue);
        expect(t.publisher.trackId(camera), isNull);
        expect(t.publisher.trackId(audio), 't-mic');
        expect(t.section(audio).sender.track, same(mic.track));
        expect(mic.released, isFalse);
        expect(t.types, ['publish']);

        // Its section is spent: turning it on again takes a new connection, with both in one offer.
        t.publisher.enable(camera, t.cam());
        t.answer();
        expect(t.types, ['publish', 'reset', 'publish']);
        expect(t.sent.last['tracks'], [
          {'mid': '0', 'kind': 'camera'},
          {'mid': '1', 'kind': 'audio'},
        ]);
        expect(t.peers.all, hasLength(2));
        expect(mic.released, isFalse);
        expect(t.publisher.trackId(camera), 't-cam');
        expect(t.publisher.trackId(audio), 't-mic');
      });
    });

    test('an ICE restart keeps both sections', () {
      run((t) {
        t.publishBoth();
        t.publisher.restartIce();
        t.flush();
        expect(t.sent.last['t'], 'restart');
        t.answer();
        expect(t.peers.all, hasLength(1));
        expect(t.types, ['publish', 'restart']);
        expect(t.publisher.trackId(camera), 't-cam');
        expect(t.publisher.trackId(audio), 't-mic');
      });
    });

    test('reset publishes both again in one offer', () {
      run((t) {
        final (mic, lens) = t.publishBoth();
        t.publisher.reset();
        t.answer();
        expect(t.types, ['publish', 'publish']);
        expect(t.sent.last['tracks'], [
          {'mid': '0', 'kind': 'camera'},
          {'mid': '1', 'kind': 'audio'},
        ]);
        expect(t.peers.all, hasLength(2));
        expect(mic.released, isFalse);
        expect(lens.released, isFalse);
        expect(t.section(camera).sender.track, same(lens.track));
        expect(t.publisher.trackId(camera), 't-cam');
      });
    });

    test('the camera is offered all the same when the codecs cannot be read', () {
      run((t) {
        t.codecsFail = true;
        final result = outcome(t.publisher.enable(camera, t.cam()));
        t.answer();
        expect(result(), 'done');
        expect(t.section(camera).codecPreferences, isNull);
        expect(t.publisher.trackId(camera), 't-cam');
      });
    });

    test('two quick changes leave the last one: on, off, on ends on, with one camera held', () {
      run((t) {
        t.publish();
        final first = t.cam();
        final last = t.cam();
        t.publisher.enable(camera, first);
        t.publisher.disable(camera);
        t.publisher.enable(camera, last);
        t.answer();
        t.flush(const Duration(seconds: 3));
        expect(t.publisher.enabled(camera), isTrue);
        expect(first.releases, 1);
        expect(last.released, isFalse);
        expect(t.section(camera).sender.track, same(last.track));
        expect(t.section(camera).sender.sending, isTrue);
        expect(t.ofType('muted').where((m) => m['trackId'] == 't-cam' && m['muted'] == true), isEmpty);
      });
    });

    test('too busy to add the camera: the connection goes and both are published again', () {
      run((t) {
        final mic = t.publish();
        final lens = t.cam();
        final result = outcome(t.publisher.enable(camera, lens));
        t.flush();
        t.refuse(t.sent.last, 'RATE_LIMITED');
        t.flush(const Duration(seconds: 3));
        expect(t.types, ['publish', 'publish', 'reset', 'publish']);
        expect(t.sent.last['tracks'], [
          {'mid': '0', 'kind': 'camera'},
          {'mid': '1', 'kind': 'audio'},
        ]);
        t.answer();
        expect(result(), 'done');
        expect(mic.released, isFalse);
        expect(lens.released, isFalse);
      });
    });

    /// The low layer of the last connection sends [kbps] from now on.
    void lowLayerSends(Harness t, int kbps) {
      var bytes = 0;
      t.peers.last.readStats = () => [
            StatsReport('out-c', 'outbound-rtp', 0, {'rid': 'c', 'bytesSent': bytes += kbps * 1000 ~/ 8}),
          ];
    }

    List<double?> scales(Harness t) => [for (final layer in t.section(camera).sender.encodings) layer.scaleResolutionDownBy];

    test('a low layer over its cap for five seconds is scaled down by 6, then by 8, and no further', () {
      run((t) {
        t.publisher.enable(camera, t.cam());
        t.answer();
        lowLayerSends(t, 196); // the cap is 150, and 1.3 times that is 195
        t.flush(const Duration(seconds: 5));
        expect(scales(t), [1, 2, 4]); // the first reading has nothing to compare with
        t.flush(second);
        expect(scales(t), [1, 2, 6]);
        t.flush(const Duration(seconds: 5));
        expect(scales(t), [1, 2, 8]);
        final calls = t.peers.last.statsCalls;
        t.flush(const Duration(seconds: 20));
        expect(scales(t), [1, 2, 8]);
        expect(t.peers.last.statsCalls, calls); // nothing left to do: it stops looking
      });
    });

    test('a low layer within its cap is left as it is', () {
      run((t) {
        t.publisher.enable(camera, t.cam());
        t.answer();
        lowLayerSends(t, 195);
        t.flush(const Duration(seconds: 30));
        expect(scales(t), [1, 2, 4]);
      });
    });

    test('the watch stops with the camera off and starts again with a new section', () {
      run((t) {
        t.publisher.enable(camera, t.cam());
        t.answer();
        lowLayerSends(t, 400);
        t.flush(const Duration(seconds: 4));
        t.publisher.disable(camera);
        t.flush();
        final calls = t.peers.last.statsCalls;
        t.flush(const Duration(seconds: 10));
        expect(t.peers.last.statsCalls, calls);
        expect(scales(t), [1, 2, 4]);

        // On again, on the same section: it counts from zero.
        t.publisher.enable(camera, t.cam());
        t.flush(const Duration(seconds: 5));
        expect(scales(t), [1, 2, 4]);
        t.flush(second);
        expect(scales(t), [1, 2, 6]);

        // A new connection sends the layer as the meeting says, and is watched from the start.
        t.publisher.reset();
        t.answer();
        expect(scales(t), [1, 2, 4]);
        lowLayerSends(t, 400);
        t.flush(const Duration(seconds: 6));
        expect(scales(t), [1, 2, 6]);
      });
    });

    test('does not carry a shared screen', () {
      run((t) {
        expect(() => t.publisher.enable(MediaKind.screen, t.cam()), throwsArgumentError);
      });
    });
  });
}
