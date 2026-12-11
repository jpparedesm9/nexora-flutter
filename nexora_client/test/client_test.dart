// The whole client against a room played by hand: the cases of the web client's client.test.ts that apply to
// audio, and what a phone adds (a network that changes, a permission dialog that takes its time).
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:nexora_client/nexora_client.dart';
import 'package:test/test.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

import 'fakes.dart';

const token = 'eyJ-secret.participant-token';
const failed = RTCPeerConnectionState.RTCPeerConnectionStateFailed;
const second = Duration(seconds: 1);

/// Enough for the socket to come back after being lost once.
const reconnection = Duration(milliseconds: 1500);

/// Moves the clock of a test that has one of its own.
typedef Flush = void Function([Duration by]);

/// A client that asked to join, in a room with one other person, Ana, whose microphone is on.
class Joined {
  Joined(this.phone, {bool audio = true, bool camera = false})
      : client =
            createNexoraClientWithPorts(server: 'https://meet.example.com', token: token, ports: phone.ports) {
    unawaited(client.join(audio: audio, camera: camera));
  }

  /// Already inside, with the microphone published.
  static Future<Joined> withMicrophone() async {
    final t = Joined(FakePhone());
    await t.settle();
    t.welcome();
    await t.settle();
    t.confirmPublish();
    await t.settle();
    return t;
  }

  final FakePhone phone;
  final NexoraClient client;

  /// Whether the room confirmed the microphone.
  bool published = false;

  /// What the room confirmed of this person, by its track id.
  final own = <String, String>{};

  /// The meeting of the welcomes that do not say another.
  Map<String, Object?> meeting = const {};

  /// What the room says a host gave; null: a room where hosts give nothing.
  List<Map<String, Object?>>? grants;

  /// Video tracks of others the room lists in its welcomes.
  final cameras = <Map<String, dynamic>>[];

  FakeSocket get socket => phone.sockets.last;
  List<Map<String, dynamic>> get sentOnLastSocket => socket.messages;
  List<Map<String, dynamic>> ofType(String t) => [
        for (final message in sentOnLastSocket)
          if (message['t'] == t) message,
      ];
  List<Object?> get types => [for (final message in sentOnLastSocket) message['t']];

  List<FakePeerConnection> get sending => [
        for (final peer in phone.peers.all)
          if (peer.ops.any((op) => op.startsWith('addTransceiver'))) peer,
      ];
  List<FakePeerConnection> get receiving => [
        for (final peer in phone.peers.all)
          if (!peer.ops.any((op) => op.startsWith('addTransceiver'))) peer,
      ];

  Future<void> settle() => pumpEventQueue();

  void welcome({
    bool resumed = false,
    List<Object?> iceServers = const [],
    Map<String, Object?>? meeting,
    List<Map<String, dynamic>>? ownTracks,
  }) {
    socket.open();
    socket.receive(welcomeMessage(
      others: [participantJson(2)],
      tracks: [
        trackJson('mic-ana', 2),
        ...cameras,
        ...ownTracks ??
            [
              if (resumed && published)
                for (final MapEntry(key: trackId, value: kind) in own.entries) trackJson(trackId, 1, kind: kind),
            ],
      ],
      resumed: resumed,
      iceServers: iceServers,
      meeting: meeting ?? this.meeting,
      grants: grants,
    ));
  }

  void welcomeAgain({required bool resumed}) => welcome(resumed: resumed);

  /// The room's `published` for the last `publish`: `own-mic` and `own-cam`.
  void confirmPublish() {
    published = true;
    final request = ofType('publish').last;
    final tracks = [
      for (final track in request['tracks'] as List)
        {'trackId': track['kind'] == 'audio' ? 'own-mic' : 'own-cam', 'mid': track['mid'], 'kind': track['kind']},
    ];
    for (final track in tracks) {
      own[track['trackId'] as String] = track['kind'] as String;
    }
    socket.receive({'t': 'published', 'reqId': request['reqId'], 'sdp': 'v=0\r\nanswer\r\n', 'tracks': tracks});
  }

  void refuse(Object? reqId, String code) =>
      socket.receive({'t': 'error', 'reqId': reqId, 'code': code, 'message': 'no'});
}

/// Runs [body] on a clock of its own, with a client that has just asked to join.
void onItsOwnClock(void Function(Joined t, Flush flush, FakeAsync async) body, {bool camera = false}) =>
    fakeAsync((async) {
      void flush([Duration by = Duration.zero]) {
        async.elapse(by);
        async.flushMicrotasks();
      }

      final t = Joined(FakePhone(now: async.getClock(DateTime.utc(2026)).now), camera: camera);
      flush();
      body(t, flush, async);
      t.client.leave();
      flush();
    });

/// [onItsOwnClock], with the client already inside and the microphone published.
void timed(void Function(Joined t, Flush flush) body) => onItsOwnClock((t, flush, _) {
      t.welcome();
      flush();
      t.confirmPublish();
      flush();
      body(t, flush);
    });

/// A meeting where everybody may show their camera.
const videoMeeting = {
  'permissions': {'canUnmute': true, 'canVideo': true, 'canShareScreen': true, 'canChat': false},
};

/// [timed], in a meeting where everybody may show their camera.
void inVideoMeeting(void Function(Joined t, Flush flush) body) => onItsOwnClock((t, flush, _) {
      t.meeting = videoMeeting;
      t.welcome();
      flush();
      t.confirmPublish();
      flush();
      body(t, flush);
    });

/// [inVideoMeeting], having joined with the camera: it and the microphone are published, in one offer.
void showing(void Function(Joined t, Flush flush) body, {bool ana = false}) => onItsOwnClock((t, flush, _) {
      t.meeting = videoMeeting;
      if (ana) t.cameras.add(trackJson('cam-ana', 2, kind: 'camera'));
      t.welcome();
      t.socket.answersPings = true; // some of these last longer than a silent socket is kept
      flush();
      t.confirmPublish();
      flush();
      body(t, flush);
    }, camera: true);

/// A class: only who a host gave the floor to may show their camera. This person has it, and joined with the camera.
void inClass(void Function(Joined t, Flush flush) body) => onItsOwnClock((t, flush, _) {
      t.grants = [
        {
          'participantId': ptc(1),
          'kinds': ['camera']
        }
      ];
      t.welcome();
      flush();
      t.confirmPublish();
      flush();
      body(t, flush);
    }, camera: true);

/// The last `muted` sent about [trackId].
Map<String, dynamic>? lastMuted(Joined t, String trackId) =>
    t.ofType('muted').where((message) => message['trackId'] == trackId).lastOrNull;

/// What the camera of the connection that sends has sent, as its statistics tell it.
void cameraSent(Joined t, int Function() bytes) {
  t.sending.last.readStats = () => [
        StatsReport('out-a', 'outbound-rtp', 0, {'kind': 'video', 'rid': 'a', 'bytesSent': bytes()}),
        StatsReport('out-mic', 'outbound-rtp', 0, {'kind': 'audio', 'bytesSent': 77}),
      ];
}

/// [timed], with Ana's camera on too.
void withCamera(void Function(Joined t, Flush flush) body) => onItsOwnClock((t, flush, _) {
      t.cameras.add(trackJson('cam-ana', 2, kind: 'camera'));
      t.welcome();
      flush();
      t.confirmPublish();
      flush();
      body(t, flush);
    });

/// A box of Ana's camera: small enough for the low layer, unless [height] says otherwise.
ViewTile box({double height = 90}) =>
    ViewTile(participantId: ptc(2), kind: MediaKind.camera, width: 120, height: height);

/// The video asked for in each `view` sent on the last socket.
List<Object?> views(Joined t) => [for (final message in t.ofType('view')) message['video']];

List<Map<String, String>> anaAt(String rid) => [
      {'trackId': 'cam-ana', 'rid': rid}
    ];

const standardMedia = {
  'version': 1,
  'profile': 'standard',
  'camera': {
    'layers': {
      'a': {'kbps': 800, 'scale': 1},
      'b': {'kbps': 300, 'scale': 2},
      'c': {'kbps': 100, 'scale': 4},
    },
    'maxFps': 24,
    'minHeight': {'a': 540, 'b': 240},
  },
  'videoBudgetKbps': 1000,
  'maxCameras': 6,
  'raise': 'group',
  'layout': 'speaker',
};

void main() {
  group('video', () {
    RemoteVideo? anasCamera(Joined t) => t.client.stream(ptc(2), MediaKind.camera);

    void offerCamera(Joined t, String offerId) =>
        t.socket.receive(offerMessage(offerId, tracks: {'0': 'cam-ana'}, newSession: true));

    test('asks for audio first and then for the video on screen', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        expect(views(t), [isEmpty, anaAt('c')]);
      });
    });

    test('asks for audio first also when the screen was there before the welcome', () {
      onItsOwnClock((t, flush, _) {
        t.cameras.add(trackJson('cam-ana', 2, kind: 'camera'));
        t.client.show([box()]);
        t.welcome();
        flush();
        expect(views(t), [isEmpty, anaAt('c')]);
      });
    });

    test('asks for audio only while nothing is on screen', () {
      withCamera((t, flush) {
        t.client.show([]);
        flush();
        expect(views(t), [isEmpty]);
      });
    });

    test('declares the media policy only to a room that announced one', () {
      onItsOwnClock((t, flush, _) {
        t.welcome();
        flush();
        expect(t.ofType('capabilities').single.containsKey('mediaPolicy'), isFalse);
      });
      onItsOwnClock((t, flush, _) {
        t.welcome(meeting: {'media': standardMedia});
        flush();
        expect(t.ofType('capabilities').single['mediaPolicy'], 1);
      });
    });

    test('sends at most five views a second, and then the latest', () {
      withCamera((t, flush) {
        flush(second);
        final before = t.ofType('view').length;
        for (var i = 0; i < 20; i++) {
          t.client.show([box(height: i.isEven ? 90 : 600)]); // layer c, layer a
          flush(const Duration(milliseconds: 5));
        }
        expect(t.ofType('view').length - before, 5);
        expect(views(t).last, anaAt('c')); // the fifth

        flush(second);
        expect(t.ofType('view').length - before, 6);
        expect(views(t).last, anaAt('a')); // the twentieth
      });
    });

    test('does not send the same view twice', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        t.client.show([box(height: 91)]); // the same layer
        t.socket.receive({'t': 'speakers', 'participantIds': [ptc(2)]});
        flush();
        expect(t.ofType('view'), hasLength(2));
      });
    });

    test('asks again, backing off, for video the room could not give', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        for (final seconds in [1, 2, 4, 8, 8]) {
          final sent = t.ofType('view').length;
          t.socket.receive({
            't': 'viewing',
            'reqId': t.ofType('view').last['reqId'],
            'video': <Object>[],
            'failed': ['cam-ana'],
          });
          flush(Duration(seconds: seconds) - const Duration(milliseconds: 100));
          expect(t.ofType('view'), hasLength(sent), reason: 'before $seconds s');
          flush(const Duration(milliseconds: 100));
          expect(t.ofType('view'), hasLength(sent + 1), reason: 'after $seconds s');
        }
      });
    });

    test('rebuilds the receiving connection after three refusals for budget', () {
      withCamera((t, flush) {
        offerCamera(t, 'o1');
        flush();
        t.client.show([box()]);
        flush();
        void refuseView() {
          t.refuse(t.ofType('view').last['reqId'], 'VIDEO_BUDGET_EXCEEDED');
          flush();
        }

        refuseView();
        flush(second);
        refuseView();
        flush(second * 2);
        expect(t.ofType('reset'), isEmpty);
        refuseView();

        expect(t.ofType('reset').single, containsPair('receive', true));
        expect(views(t).reversed.take(2), [anaAt('c'), isEmpty]); // audio first, again
      });
    });

    test('asks for no video while out of sight, and for it again when back', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        t.client.setVisible(false);
        flush();
        expect(views(t).last, isEmpty);
        t.client.setVisible(true);
        flush();
        expect(views(t).last, anaAt('c'));
      });
    });

    test('gives the video of a person once it arrives, and nothing after trackRemoved', () {
      withCamera((t, flush) {
        var changes = 0;
        t.client.changes.listen((_) => changes++);
        t.client.show([box()]);
        flush();
        expect(anasCamera(t), isNull);

        offerCamera(t, 'o1');
        flush();
        expect(anasCamera(t)?.track.id, 'rtc-0');
        expect(anasCamera(t)?.stream?.id, 'stream-0');
        expect(t.client.stream(ptc(2), MediaKind.screen), isNull);
        expect(t.client.stream(ptc(2), MediaKind.audio), isNull);
        expect(changes, 1);

        t.socket.receive({'t': 'trackRemoved', 'trackId': 'cam-ana'});
        flush();
        expect(anasCamera(t), isNull);
        expect(changes, greaterThan(1));
      });
    });

    test('gives nothing of someone who left, also if a late offer names their camera', () {
      withCamera((t, flush) {
        offerCamera(t, 'o1');
        flush();
        t.socket.receive({'t': 'left', 'participantId': ptc(2)});
        flush();
        expect(anasCamera(t), isNull);
        t.socket.receive(offerMessage('o2', tracks: {'1': 'cam-ana'}));
        t.socket.receive({'t': 'trackAdded', 'track': trackJson('cam-ana', 2, kind: 'camera')});
        flush();
        expect(anasCamera(t), isNull);
      });
    });

    test('lets go of video the room says it no longer sends', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        offerCamera(t, 'o1');
        flush();
        t.client.show([]);
        flush();
        t.socket.receive({'t': 'viewing', 'reqId': t.ofType('view').last['reqId'], 'video': <Object>[], 'failed': <Object>[]});
        flush();
        expect(anasCamera(t), isNull);
      });
    });

    test('after a network change asks for the video again on the new connection', () {
      withCamera((t, flush) {
        t.client.show([box()]);
        flush();
        offerCamera(t, 'o1');
        flush();
        t.client.networkChanged();
        flush();
        t.welcomeAgain(resumed: true);
        flush();

        expect(anasCamera(t), isNull); // no frame of the old connection
        expect(views(t), [isEmpty, anaAt('c')]);
        offerCamera(t, 'o2');
        flush();
        expect(anasCamera(t), isNotNull);
      });
    });

    test('forgets the video that went while the socket was down', () {
      withCamera((t, flush) {
        offerCamera(t, 'o1');
        flush();
        t.socket.drop();
        flush(reconnection);
        t.cameras.clear();
        t.welcomeAgain(resumed: true);
        flush();
        expect(anasCamera(t), isNull);
      });
    });
  });

  group('joining', () {
    test('joins, publishes the microphone and asks for audio only', () async {
      final t = Joined(FakePhone());
      expect(t.client.state.phase, Phase.connecting);
      await t.settle();
      expect(t.socket.url.toString(), 'wss://meet.example.com/v1/rooms/ws');
      expect(t.socket.protocols, ['nexora.v1', token]);
      expect(t.client.state.local.audio, isTrue); // captured without waiting for the room

      t.welcome();
      await t.settle();
      expect(t.client.state.phase, Phase.joined);
      expect(t.client.state.local.audio, isTrue);
      expect(t.ofType('publish'), hasLength(1));
      expect(t.ofType('view').single['video'], isEmpty);
      expect(t.types.indexOf('capabilities'), lessThan(t.types.indexOf('publish')));
      t.client.leave();
    });

    test('sends capabilities with screenVp9 and nothing else', () async {
      final t = await Joined.withMicrophone();
      final sent = t.sentOnLastSocket.singleWhere((m) => m['t'] == 'capabilities');
      expect(sent.keys.toSet(), {'t', 'reqId', 'screenVp9'});
      expect(sent['screenVp9'], isTrue);
      t.client.leave();
    });

    test('finishes joining with the welcome, and a second call waits for the same one', () async {
      final phone = FakePhone();
      final client = createNexoraClientWithPorts(server: 'http://localhost:1', token: token, ports: phone.ports);
      var done = 0;
      unawaited(client.join().then((_) => done++));
      unawaited(client.join().then((_) => done++));
      await pumpEventQueue();
      expect(done, 0);
      expect(phone.sockets.all, hasLength(1));
      phone.sockets.last
        ..open()
        ..receive(welcomeMessage());
      await pumpEventQueue();
      expect(done, 2);
      client.leave();
    });

    for (final (failure, code) in [
      (MicrophoneFailure.denied, ErrorCode.deviceDenied),
      (MicrophoneFailure.missing, ErrorCode.deviceMissing),
    ]) {
      test('joins without a microphone, saying why (${failure.name})', () async {
        final t = Joined(FakePhone()..refuseMicrophone = failure);
        await t.settle();
        t.welcome();
        await t.settle();
        expect(t.client.state.phase, Phase.joined);
        expect(t.client.state.errorCode, code);
        expect(t.client.state.local.audio, isFalse);
        expect(t.ofType('publish'), isEmpty);
        t.client.leave();
      });
    }

    test('opens no microphone when asked to join without one', () async {
      final t = Joined(FakePhone(), audio: false);
      await t.settle();
      t.welcome();
      await t.settle();
      expect(t.phone.microphones, isEmpty);
      expect(t.ofType('publish'), isEmpty);
      t.client.leave();
    });

    test('lets the microphone go in a meeting that does not let people unmute', () async {
      final t = Joined(FakePhone());
      await t.settle();
      t.welcome(meeting: {
        'permissions': {'canUnmute': false, 'canVideo': false, 'canShareScreen': false, 'canChat': true},
      });
      await t.settle();
      expect(t.client.state.local.audio, isFalse);
      expect(t.phone.openMicrophones, 0);
      await t.client.setEnabled(MediaKind.audio, true);
      expect(t.phone.microphones, hasLength(1)); // not even asked for
      expect(t.ofType('publish'), isEmpty);
      t.client.leave();
    });

    test('ends with the reason when the room is full, and nothing is left open', () async {
      final t = Joined(FakePhone());
      await t.settle();
      t.socket.open();
      t.socket.receive({'t': 'error', 'code': 'NOT_ALLOWED', 'message': 'full'});
      t.socket.drop(1008);
      await t.settle();
      expect(t.client.state.phase, Phase.left);
      expect(t.client.state.leftReason, LeftReason.error);
      expect(t.client.state.errorCode, ErrorCode.roomFull);
      expect(t.phone.openMicrophones, 0);
      expect(t.phone.sockets.all, hasLength(1));
    });

    test('leaves at once with a server address of no use', () async {
      final phone = FakePhone();
      final client = createNexoraClientWithPorts(server: 'not a url', token: token, ports: phone.ports);
      await client.join();
      expect(client.state.phase, Phase.left);
      expect(client.state.leftReason, LeftReason.error);
      expect(client.state.errorCode, ErrorCode.unreachable);
      expect(phone.microphones, isEmpty);
    });

    test('releases the microphone if the person leaves while the phone is still asking for it', () async {
      final phone = FakePhone()..microphoneGate = Completer<void>();
      final client = createNexoraClientWithPorts(server: 'http://localhost:1', token: 'secret', ports: phone.ports);
      unawaited(client.join());
      client.leave();
      phone.microphoneGate!.complete();
      await pumpEventQueue();
      expect(phone.openMicrophones, 0);
    });

    test('gets out, with an error, of a welcome that does not say who we are', () async {
      final t = Joined(FakePhone());
      await t.settle();
      t.socket.open();
      t.socket.receive({...welcomeMessage(), 'self': {'name': 'Nobody'}});
      await t.settle();
      expect(t.client.state.phase, Phase.left);
      expect(t.client.state.leftReason, LeftReason.error);
      expect(t.client.state.errorCode, ErrorCode.unreachable);
      expect(t.types, ['leave']);
      expect(t.socket.closed, isTrue);
      expect(t.phone.openMicrophones, 0);
    });

    test('tells whoever listens, from then on', () async {
      final t = Joined(FakePhone());
      final seen = <Phase>[];
      final subscription = t.client.changes.listen((state) => seen.add(state.phase));
      await t.settle();
      t.welcome();
      await t.settle();
      t.client.leave();
      await t.settle();
      expect(seen, contains(Phase.joined));
      expect(seen.last, Phase.left);
      await subscription.cancel();
    });
  });

  group('reconnecting', () {
    test('keeps the audio when only the socket was lost', () {
      timed((t, flush) {
        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        t.socket.drop();
        flush();
        expect(t.client.state.phase, Phase.reconnecting);
        flush(reconnection);
        expect(t.phone.sockets.all, hasLength(2));
        t.welcomeAgain(resumed: true);
        flush();
        expect(t.client.state.phase, Phase.joined);
        expect(t.ofType('reset'), isEmpty);
        expect(t.ofType('publish'), isEmpty);
        expect(t.ofType('view'), hasLength(1));
        expect(t.ofType('capabilities'), hasLength(1));
        expect(t.phone.peers.all, hasLength(2));
        expect(t.phone.openMicrophones, 1);
        expect(t.client.state.local.audio, isTrue);
      });
    });

    test('keeps the TURN servers it had when a later welcome brings only STUN', () {
      const stun = {'urls': 'stun:stun.example.com:3478'};
      const turn = {
        'urls': ['turn:turn.example.com:3478?transport=udp'],
        'username': 'u',
        'credential': 'c',
      };
      const fresh = {
        'urls': ['turns:turn.example.com:443'],
        'username': 'u2',
        'credential': 'c2',
      };
      onItsOwnClock((t, flush, _) {
        t.welcome(iceServers: [stun, turn]);
        flush();
        t.confirmPublish();
        flush();
        t.socket.drop();
        t.sending.last.emit(failed);
        flush(reconnection);
        t.welcome(resumed: true, iceServers: [stun]);
        flush();
        expect(t.sending, hasLength(2));
        expect(t.sending.last.configuration['iceServers'], [stun, turn]);

        // New TURN servers replace the old ones.
        t.confirmPublish();
        flush();
        t.socket.drop();
        t.sending.last.emit(failed);
        flush(reconnection);
        t.welcome(resumed: true, iceServers: [stun, fresh]);
        flush();
        expect(t.sending.last.configuration['iceServers'], [stun, fresh]);
      });
    });

    test('resets and publishes again when the connections died', () {
      timed((t, flush) {
        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        t.socket.drop();
        t.sending.single.emit(failed);
        t.receiving.single.emit(failed);
        flush(reconnection);
        t.welcomeAgain(resumed: true);
        flush();
        expect(t.ofType('reset').single, allOf(containsPair('publish', true), containsPair('receive', true)));
        expect(t.types.indexOf('reset'), lessThan(t.types.indexOf('publish')));
        expect(t.ofType('view'), hasLength(1));
        expect(t.sending, hasLength(2));
        expect(t.phone.openMicrophones, 1);

        t.socket.receive(offerMessage('o2', newSession: true));
        flush();
        expect(t.ofType('answer').single['offerId'], 'o2');
        expect(t.receiving, hasLength(2));
      });
    });

    test('starts both connections again after being away longer than the room waits', () {
      timed((t, flush) {
        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        t.socket.drop();
        flush(reconnection);
        t.welcomeAgain(resumed: false);
        flush();
        expect(t.ofType('reset'), isEmpty); // the room has nothing to forget
        expect(t.ofType('publish'), hasLength(1));
        expect(t.ofType('view'), hasLength(1));
        expect(t.sending, hasLength(2));
        expect(t.receiving.single.closeCalls, 1);
      });
    });

    test('does a reset the room refused as too frequent again, a second later', () {
      onItsOwnClock((t, flush, _) {
        t.welcome(resumed: true); // the app was restarted while the room still held its place
        flush();
        expect(t.ofType('reset').single, allOf(containsPair('publish', true), containsPair('receive', true)));
        t.refuse(t.ofType('reset').single['reqId'], 'RATE_LIMITED');
        flush(second);
        expect([for (final r in t.ofType('reset')) (r['publish'], r['receive'])], [(true, true), (true, true)]);
        expect(t.ofType('publish'), hasLength(2));
        expect(t.sending, hasLength(2));
      });
    });

    test('resets the sending side when the welcome lists an own track it never heard of', () {
      onItsOwnClock((t, flush, _) {
        t.welcome();
        flush();
        expect(t.ofType('publish'), hasLength(1)); // its answer is lost with the socket
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: true, ownTracks: [trackJson('own-lost', 1)]);
        flush();
        expect(t.ofType('reset').single, allOf(containsPair('publish', true), containsPair('receive', false)));
        expect(t.types.indexOf('reset'), lessThan(t.types.indexOf('capabilities')));
        expect(t.types.indexOf('reset'), lessThan(t.types.indexOf('publish')));
        expect(t.sending, hasLength(2));
        expect(t.client.state.local.audio, isTrue);
      });
    });

    test('answers no offer of before after reconnecting', () {
      timed((t, flush) {
        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        final gate = t.phone.peers.hold('setRemoteDescription');
        t.socket.receive(offerMessage('o2', mids: ['0', '1']));
        flush();
        t.socket.drop();
        t.receiving.single.emit(failed);
        flush(reconnection);
        t.welcomeAgain(resumed: true);
        flush();
        expect(t.ofType('reset').single, allOf(containsPair('publish', false), containsPair('receive', true)));
        gate.release();
        flush();
        expect(t.ofType('answer'), isEmpty);
        t.socket.receive(offerMessage('o3', newSession: true));
        flush();
        expect(t.ofType('answer').single['offerId'], 'o3');
      });
    });

    test('resets the receiving side when the room refuses an answer, and waits longer if it goes on', () {
      timed((t, flush) {
        int resets() => t.ofType('reset').length;
        void refuseLastAnswer(String code) {
          t.refuse(t.ofType('answer').last['reqId'], code);
          flush();
        }

        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        t.refuse('ans-999', 'RATE_LIMITED'); // not one of ours
        flush();
        expect(resets(), 0);

        refuseLastAnswer('MEDIA_UNAVAILABLE');
        expect(resets(), 1);
        expect(t.types.lastIndexOf('view'), greaterThan(t.types.lastIndexOf('reset')));
        t.socket.receive(offerMessage('o2')); // even without newSession
        flush();
        expect(t.receiving, hasLength(2));
        expect(t.receiving.first.closeCalls, 1);

        refuseLastAnswer('RATE_LIMITED');
        expect(resets(), 1); // the second within a minute waits
        flush(second);
        expect(resets(), 2);
      });
    });

    test('after a network change restarts the sending side and resets the receiving one', () async {
      final t = await Joined.withMicrophone();
      t.client.networkChanged();
      await t.settle();
      expect(t.client.state.phase, Phase.reconnecting);
      t.welcomeAgain(resumed: true); // new socket, listing our own track
      await t.settle();
      expect(t.phone.sockets.all, hasLength(2));
      expect(t.sentOnLastSocket, contains(containsPair('t', 'restart')));
      expect(t.sentOnLastSocket,
          contains(allOf(containsPair('t', 'reset'), containsPair('publish', false), containsPair('receive', true))));
      expect(t.sentOnLastSocket, contains(containsPair('t', 'view')));
      expect(t.sentOnLastSocket, isNot(contains(containsPair('t', 'publish'))));
      t.client.leave();
    });

    test('after a network change keeps the old receiving connection until the room offers on a new one', () async {
      final t = await Joined.withMicrophone();
      t.socket.receive(offerMessage('o1', newSession: true));
      await t.settle();
      final old = t.receiving.last;

      t.client.networkChanged();
      await t.settle();
      t.welcomeAgain(resumed: true);
      await t.settle();
      expect(old.closeCalls, 0);

      t.socket.receive(offerMessage('o2', newSession: true));
      await t.settle();
      expect(old.closeCalls, 1);
      expect(t.receiving.last, isNot(same(old)));
      t.client.leave();
    });

    test('does not restart anything on a later reconnection the network had nothing to do with', () {
      timed((t, flush) {
        t.client.networkChanged();
        flush();
        t.welcomeAgain(resumed: true);
        flush();
        t.socket.receive({'t': 'published', 'reqId': t.ofType('restart').single['reqId'], 'sdp': 'v=0\r\n', 'tracks': []});
        flush();
        t.socket.drop();
        flush(reconnection);
        t.welcomeAgain(resumed: true);
        flush();
        expect(t.ofType('restart'), isEmpty);
        expect(t.ofType('reset'), isEmpty);
      });
    });

    test('says capabilities and view again when the room was too busy to hear them', () {
      timed((t, flush) {
        t.refuse(t.ofType('capabilities').single['reqId'], 'RATE_LIMITED');
        t.refuse(t.ofType('view').single['reqId'], 'RATE_LIMITED');
        flush(second);
        expect(t.ofType('capabilities'), hasLength(2));
        expect(t.ofType('view'), hasLength(2));
      });
    });
  });

  group('the microphone', () {
    test('goes off when a host says so, and is not published again', () {
      timed((t, flush) {
        t.socket.receive({'t': 'command', 'action': 'mute'});
        flush(const Duration(seconds: 5));
        expect(t.phone.openMicrophones, 0);
        expect(t.client.state.local.audio, isFalse);
        expect(t.ofType('muted').last, allOf(containsPair('trackId', 'own-mic'), containsPair('muted', true)));
        expect(t.ofType('publish'), hasLength(1));
      });
    });

    test('goes off when the room removes its track', () {
      timed((t, flush) {
        t.socket.receive({'t': 'trackRemoved', 'trackId': 'own-mic'});
        flush(const Duration(seconds: 5));
        expect(t.phone.openMicrophones, 0);
        expect(t.client.state.local.audio, isFalse);
        expect(t.ofType('publish'), hasLength(1));
      });
    });

    test('is muted and unmuted without publishing again', () async {
      final t = await Joined.withMicrophone();
      await t.client.setEnabled(MediaKind.audio, false);
      await t.settle();
      expect(t.client.state.local.audio, isFalse);
      expect(t.phone.openMicrophones, 0);
      await t.client.setEnabled(MediaKind.audio, true);
      await t.settle();
      expect(t.client.state.local.audio, isTrue);
      expect(t.phone.openMicrophones, 1);
      expect([for (final m in t.ofType('muted')) m['muted']], [true, false]);
      expect(t.ofType('publish'), hasLength(1));
      t.client.leave();
    });

    test('is not opened again when it is already on', () async {
      final t = await Joined.withMicrophone();
      await t.client.setEnabled(MediaKind.audio, true);
      expect(t.phone.microphones, hasLength(1));
      t.client.leave();
    });

    test('leaves no microphone open after tapping the button many times', () async {
      final t = await Joined.withMicrophone();
      for (var i = 0; i < 5; i++) {
        unawaited(t.client.setEnabled(MediaKind.audio, false));
        unawaited(t.client.setEnabled(MediaKind.audio, true));
      }
      unawaited(t.client.setEnabled(MediaKind.audio, false));
      await t.settle();
      expect(t.phone.openMicrophones, 0);
      expect(t.client.state.local.audio, isFalse);
      t.client.leave();
    });

    test('the screen is not handled yet: asking does nothing', () async {
      final t = await Joined.withMicrophone();
      final count = t.sentOnLastSocket.length;
      await t.client.setEnabled(MediaKind.screen, true);
      await t.settle();
      expect(t.sentOnLastSocket, hasLength(count));
      expect(t.phone.microphones, hasLength(1));
      t.client.leave();
    });

    for (final (code, told) in [
      ('MEDIA_UNAVAILABLE', MediaErrorCode.mediaUnavailable),
      ('NOT_ALLOWED', null),
    ]) {
      test('is off when the room refuses it ($code)', () async {
        final t = Joined(FakePhone());
        await t.settle();
        t.welcome();
        await t.settle();
        t.refuse(t.ofType('publish').single['reqId'], code);
        await t.settle();
        expect(t.client.state.local.audio, isFalse);
        expect(t.phone.openMicrophones, 0);
        expect(t.client.state.mediaError?.code, told);
        t.client.leave();
      });
    }

    test('tells the room when this person speaks, and stops on mute', () {
      timed((t, flush) {
        t.phone.level = 0.1;
        flush(const Duration(milliseconds: 300));
        expect([for (final m in t.ofType('speaking')) m['on']], [true]);
        unawaited(t.client.setEnabled(MediaKind.audio, false));
        flush(const Duration(milliseconds: 300));
        expect([for (final m in t.ofType('speaking')) m['on']], [true, false]);
        expect(t.phone.openMeters, 0);
      });
    });

    test('says again that it is speaking after a reconnection', () {
      timed((t, flush) {
        t.phone.level = 0.1;
        flush(const Duration(milliseconds: 300));
        t.socket.drop();
        flush(reconnection);
        t.welcomeAgain(resumed: true);
        flush();
        expect([for (final m in t.ofType('speaking')) m['on']], [true]);
      });
    });
  });

  group('leaving', () {
    test('says leave and stops everything', () {
      onItsOwnClock((t, flush, async) {
        t.welcome();
        flush();
        t.confirmPublish();
        t.socket.receive(offerMessage('o1', newSession: true));
        flush();
        t.client.leave();
        expect(t.ofType('leave'), hasLength(1));
        expect(t.client.state.phase, Phase.left);
        expect(t.client.state.leftReason, LeftReason.left);
        expect(t.client.state.errorCode, isNull);
        expect(t.client.state.local.audio, isFalse);
        flush(const Duration(minutes: 1));
        expect(t.phone.openMicrophones, 0);
        expect(t.phone.openMeters, 0);
        expect([for (final peer in t.phone.peers.all) peer.closeCalls], [1, 1]);
        expect(t.socket.closed, isTrue);
        expect(t.phone.sockets.all, hasLength(1));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('ends when the room closes it', () async {
      final t = await Joined.withMicrophone();
      t.socket.receive({'t': 'closed', 'reason': 'kicked'});
      await t.settle();
      expect(t.client.state.phase, Phase.left);
      expect(t.client.state.leftReason, LeftReason.kicked);
      expect(t.client.state.errorCode, isNull);
      expect(t.client.state.local.audio, isFalse);
      expect(t.phone.openMicrophones, 0);
    });

    test('can join again', () async {
      final t = await Joined.withMicrophone();
      t.client.leave();
      unawaited(t.client.join());
      expect(t.client.state.phase, Phase.connecting);
      expect(t.client.state.participants, isEmpty);
      await t.settle();
      expect(t.phone.sockets.all, hasLength(2));
      t.published = false;
      t.welcome();
      await t.settle();
      expect(t.client.state.phase, Phase.joined);
      expect(t.phone.openMicrophones, 1);
      t.client.leave();
    });
  });

  group('the camera', () {
    const cameraAndMicrophone = [
      {'mid': '0', 'kind': 'camera'},
      {'mid': '1', 'kind': 'audio'},
    ];

    test('joins with the camera when asked, and says so', () {
      showing((t, flush) {
        expect(t.ofType('publish').single['tracks'], cameraAndMicrophone);
        expect(t.client.state.local.camera, isTrue);
        expect(t.client.state.local.audio, isTrue);
        expect(t.client.state.local.facing, CameraFacing.front);
        expect(t.phone.facings, [CameraFacing.front]);
        expect(t.phone.openCameras, 1);
      });
    });

    test('turning the camera on asks the phone and publishes; off releases it and tells the room', () {
      inVideoMeeting((t, flush) {
        t.client.setEnabled(MediaKind.camera, true);
        flush();
        expect(t.phone.openCameras, 1);
        expect(t.ofType('publish').last['tracks'], [
          {'mid': '1', 'kind': 'camera'}
        ]);
        expect(t.client.state.local.camera, isTrue);
        t.confirmPublish();
        flush();
        t.client.setEnabled(MediaKind.camera, false);
        flush();
        expect(t.phone.openCameras, 0);
        expect(t.client.state.local.camera, isFalse);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
        // The microphone is none of this.
        expect(t.client.state.local.audio, isTrue);
        expect(t.phone.openMicrophones, 1);
        expect(lastMuted(t, 'own-mic'), isNull);
        expect(t.sending, hasLength(1));
      });
    });

    test('does not open the camera when the meeting does not allow it', () {
      timed((t, flush) {
        t.client.setEnabled(MediaKind.camera, true);
        flush(const Duration(seconds: 5));
        expect(t.phone.facings, isEmpty); // the phone was not even asked
        expect(t.ofType('publish'), hasLength(1));
        expect(t.client.state.local.camera, isFalse);
      });
    });

    test('lets the camera go when it joined with one in a meeting that does not allow it', () {
      onItsOwnClock((t, flush, _) {
        expect(t.phone.openCameras, 1);
        t.welcome();
        flush();
        expect(t.phone.openCameras, 0);
        expect(t.client.state.local.camera, isFalse);
        expect(t.ofType('publish').single['tracks'], [
          {'mid': '0', 'kind': 'audio'}
        ]);
      }, camera: true);
    });

    test('a grant lets the camera be turned on and turns nothing on by itself', () {
      onItsOwnClock((t, flush, _) {
        t.grants = [];
        t.welcome();
        flush();
        t.confirmPublish();
        flush();
        t.socket.receive({
          't': 'granted',
          'participantId': ptc(1),
          'kinds': ['camera']
        });
        flush(const Duration(seconds: 5));
        expect(t.phone.facings, isEmpty);
        expect(t.client.state.local.camera, isFalse);
        expect(t.ofType('publish'), hasLength(1));
        t.client.setEnabled(MediaKind.camera, true);
        flush();
        expect(t.phone.openCameras, 1);
        expect(t.ofType('publish').last['tracks'], [
          {'mid': '1', 'kind': 'camera'}
        ]);
      });
    });

    test('the host\'s stopVideo turns it off and it stays off', () {
      showing((t, flush) {
        t.socket.receive({'t': 'command', 'action': 'stopVideo'});
        flush(const Duration(seconds: 5));
        expect(t.phone.openCameras, 0);
        expect(t.phone.cameras, hasLength(1));
        expect(t.client.state.local.camera, isFalse);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
        expect(t.ofType('publish'), hasLength(1));
        expect(t.client.state.local.audio, isTrue);
      });
    });

    test('a revoked grant turns it off', () {
      inClass((t, flush) {
        expect(t.client.state.local.camera, isTrue);
        t.socket.receive({'t': 'granted', 'participantId': ptc(1), 'kinds': <String>[]});
        flush(const Duration(seconds: 5));
        expect(t.phone.openCameras, 0);
        expect(t.client.state.local.camera, isFalse);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
      });
    });

    for (final (why, failure, noCamera, code) in [
      ('denies', CameraFailure.denied, false, MediaErrorCode.deviceDenied),
      ('does not have', CameraFailure.missing, false, MediaErrorCode.deviceMissing),
      ('cannot open', null, true, MediaErrorCode.deviceMissing),
    ]) {
      test('a camera the phone $why leaves the person in the meeting with a media error', () async {
        final t = Joined(FakePhone(noCamera: noCamera)..refuseCamera = failure);
        t.meeting = videoMeeting;
        await t.settle();
        t.welcome();
        await t.settle();
        t.confirmPublish();
        await t.settle();
        await t.client.setEnabled(MediaKind.camera, true);
        await t.settle();
        expect(t.client.state.phase, Phase.joined);
        expect(t.client.state.mediaError, MediaError(id: 1, kind: MediaKind.camera, code: code));
        expect(t.client.state.local.camera, isFalse);
        expect(t.client.state.local.audio, isTrue);
        expect(t.ofType('publish'), hasLength(1));
        t.client.leave();
      });
    }

    test('a camera the room refuses is told as a media error of the camera', () {
      inVideoMeeting((t, flush) {
        t.client.setEnabled(MediaKind.camera, true);
        flush();
        t.refuse(t.ofType('publish').last['reqId'], 'MEDIA_UNAVAILABLE');
        flush();
        expect(
          t.client.state.mediaError,
          const MediaError(id: 1, kind: MediaKind.camera, code: MediaErrorCode.mediaUnavailable), // told once
        );
        expect(t.client.state.local.camera, isFalse);
        expect(t.phone.openCameras, 0);
      });
    });

    test('a camera failure is forgotten once the camera is on', () async {
      final phone = FakePhone()..refuseCamera = CameraFailure.denied;
      final t = Joined(phone)..meeting = videoMeeting;
      await t.settle();
      t.welcome();
      await t.settle();
      t.confirmPublish();
      await t.settle();
      await t.client.setEnabled(MediaKind.camera, true);
      await t.settle();
      expect(t.client.state.mediaErrors[MediaKind.camera]?.code, MediaErrorCode.deviceDenied);

      phone.refuseCamera = null; // the person allowed it and tapped again
      unawaited(t.client.setEnabled(MediaKind.camera, true));
      await t.settle();
      t.confirmPublish();
      await t.settle();
      expect(t.client.state.local.camera, isTrue);
      expect(t.client.state.mediaErrors, isEmpty);
      expect(t.client.state.mediaError, isNull);

      unawaited(t.client.setEnabled(MediaKind.camera, false));
      await t.settle();
      expect(t.client.state.local.camera, isFalse);
      expect(t.client.state.mediaErrors, isEmpty); // off by the person: nothing to explain
      t.client.leave();
    });

    test('the microphone and the camera refused together are each told', () {
      showing((t, flush) {
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: false);
        flush();
        t.refuse(t.ofType('publish').last['reqId'], 'MEDIA_UNAVAILABLE');
        flush();
        expect(t.client.state.local.audio, isFalse);
        expect(t.client.state.local.camera, isFalse);
        expect(
          {for (final e in t.client.state.mediaErrors.entries) e.key: e.value.code},
          {MediaKind.audio: MediaErrorCode.mediaUnavailable, MediaKind.camera: MediaErrorCode.mediaUnavailable},
        );
        expect(t.client.state.mediaError?.id, 2); // the latest of them
      });
    });

    test('flipCamera flips the open camera and facing follows', () {
      showing((t, flush) {
        t.client.flipCamera();
        flush();
        expect(t.phone.cameras.single.flips, 1);
        expect(t.client.state.local.facing, CameraFacing.back);
        expect(t.ofType('publish'), hasLength(1)); // the same track: the room hears nothing
        expect(t.phone.openCameras, 1);

        // A phone with one camera: nothing changes.
        t.phone.cameras.single.failFlip = true;
        t.client.flipCamera();
        flush();
        expect(t.client.state.local.facing, CameraFacing.back);
        expect(t.client.state.local.camera, isTrue);
      });
    });

    test('flipCamera does nothing with the camera off', () {
      inVideoMeeting((t, flush) {
        t.client.flipCamera();
        flush();
        expect(t.phone.facings, isEmpty);
        expect(t.client.state.local.facing, CameraFacing.front);
      });
    });

    test('the camera opens again with the facing it had', () {
      showing((t, flush) {
        t.client.flipCamera();
        flush();
        t.client.setEnabled(MediaKind.camera, false);
        flush(const Duration(seconds: 2));
        t.client.setEnabled(MediaKind.camera, true);
        flush();
        expect(t.phone.facings, [CameraFacing.front, CameraFacing.back]);
        expect(t.client.state.local.facing, CameraFacing.back);
        expect(t.phone.openCameras, 1);
      });
    });

    test('out of sight the camera is released and the room told it is muted; the microphone goes on', () {
      showing((t, flush) {
        t.client.setVisible(false);
        flush();
        expect(t.phone.openCameras, 0);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
        expect(t.client.state.local.camera, isTrue); // what the person wants, and what comes back
        expect(t.client.state.local.audio, isTrue);
        expect(t.phone.openMicrophones, 1);
        expect(lastMuted(t, 'own-mic'), isNull);
        expect(t.sending, hasLength(1));
      });
    });

    test('back in sight it opens the camera again and unmutes it', () {
      showing((t, flush) {
        t.client.setVisible(false);
        flush(const Duration(seconds: 3));
        t.client.setVisible(true);
        flush();
        expect(t.phone.openCameras, 1);
        expect(t.phone.cameras, hasLength(2));
        expect(lastMuted(t, 'own-cam'), containsPair('muted', false));
        expect(t.ofType('publish'), hasLength(1));
        expect(t.client.state.local.camera, isTrue);
      });
    });

    test('a camera asked for while out of sight waits until the app is seen', () {
      inVideoMeeting((t, flush) {
        t.client.setVisible(false);
        t.client.setEnabled(MediaKind.camera, true);
        flush(const Duration(seconds: 2));
        expect(t.phone.facings, isEmpty);
        t.client.setVisible(true);
        flush();
        expect(t.phone.openCameras, 1);
        expect(t.client.state.local.camera, isTrue);
      });
    });

    for (final (how, turnOff) in <(String, void Function(Joined))>[
      ('turned off', (t) => t.client.setEnabled(MediaKind.camera, false)),
      ('stopped by the host', (t) => t.socket.receive({'t': 'command', 'action': 'stopVideo'})),
    ]) {
      test('$how while out of sight: it does not come back', () {
        showing((t, flush) {
          t.client.setVisible(false);
          flush();
          turnOff(t);
          flush();
          expect(t.client.state.local.camera, isFalse);
          t.client.setVisible(true);
          flush(const Duration(seconds: 5));
          expect(t.phone.cameras, hasLength(1));
          expect(t.client.state.local.camera, isFalse);
          expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
        });
      });
    }

    test('no longer allowed when back in sight: it stays off', () {
      inClass((t, flush) {
        t.client.setVisible(false);
        flush();
        t.socket.receive({'t': 'granted', 'participantId': ptc(1), 'kinds': <String>[]});
        flush();
        t.client.setVisible(true);
        flush(const Duration(seconds: 5));
        expect(t.phone.cameras, hasLength(1));
        expect(t.client.state.local.camera, isFalse);
      });
    });

    test('back after a minute out of sight, the camera goes on again on the connection it had, whatever it has sent',
        () {
      showing((t, flush) {
        cameraSent(t, () => 4000); // a count that does not move says nothing: tried on a phone, the camera arrived
        t.client.setVisible(false);
        flush(const Duration(minutes: 1));
        t.client.setVisible(true);
        flush(const Duration(seconds: 10));
        expect(t.ofType('reset'), isEmpty);
        expect(t.sending, hasLength(1));
        expect(t.phone.sockets.all, hasLength(1));
        expect(t.phone.openCameras, 1);
        expect(t.client.state.local.camera, isTrue);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', false));
      });
    });

    test('one\'s own camera is given by stream while it is open', () {
      showing((t, flush) {
        final own = t.client.stream(ptc(1), MediaKind.camera);
        expect(own?.track, same(t.phone.cameras.single.track));
        expect(own?.stream, same(t.phone.cameras.single.stream));
        expect(t.client.stream(ptc(1), MediaKind.camera), same(own));
        expect(t.client.stream(ptc(1), MediaKind.screen), isNull);

        // Out of sight there is nothing to draw, and whoever listens is told.
        var changes = 0;
        final listening = t.client.changes.listen((_) => changes++);
        t.client.setVisible(false);
        flush();
        expect(t.client.stream(ptc(1), MediaKind.camera), isNull);
        expect(changes, greaterThan(0));
        t.client.setVisible(true);
        flush();
        expect(t.client.stream(ptc(1), MediaKind.camera)?.track, same(t.phone.cameras.last.track));
        t.client.setEnabled(MediaKind.camera, false);
        flush();
        expect(t.client.stream(ptc(1), MediaKind.camera), isNull);
        listening.cancel();
      });
    });

    test('one\'s own camera is never asked of the room, also after a reconnection', () {
      showing((t, flush) {
        final mine = ViewTile(participantId: ptc(1), kind: MediaKind.camera, width: 120, height: 90);
        t.client.show([box(), mine]);
        flush();
        expect(views(t).last, anaAt('c'));
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: true); // lists own-cam and own-mic
        flush();
        expect(views(t).last, anaAt('c'));
        expect(t.ofType('reset'), isEmpty);
      }, ana: true);
    });

    test('after a reconnection that needs a new sending connection, camera and microphone are published again', () {
      showing((t, flush) {
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: false);
        flush();
        expect(t.ofType('publish').single['tracks'], cameraAndMicrophone);
        expect(t.sending, hasLength(2));
        expect(t.phone.openCameras, 1);
        expect(t.phone.cameras, hasLength(1));
        expect(t.phone.openMicrophones, 1);
      });
    });

    test('a resumed welcome that no longer lists the camera drops it', () {
      showing((t, flush) {
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: true, ownTracks: [trackJson('own-mic', 1)]);
        flush();
        expect(t.client.state.local.camera, isFalse);
        expect(t.phone.openCameras, 0);
        expect(t.client.state.local.audio, isTrue);
        expect(t.phone.openMicrophones, 1);
        expect(t.ofType('reset'), isEmpty);
      });
    });

    test('leaving while the phone is still opening the camera releases it when it arrives', () async {
      final t = Joined(FakePhone())..meeting = videoMeeting;
      await t.settle();
      t.welcome();
      await t.settle();
      final gate = t.phone.cameraGate = Completer<void>();
      unawaited(t.client.setEnabled(MediaKind.camera, true));
      await t.settle();
      t.client.leave();
      gate.complete();
      await t.settle();
      expect(t.phone.cameras.single.released, isTrue);
    });

    test('leaving releases the open camera', () {
      showing((t, flush) {
        t.client.leave();
        flush();
        expect(t.phone.openCameras, 0);
        expect(t.phone.openMicrophones, 0);
      });
    });

    test('leaves one camera open after tapping the button many times', () {
      showing((t, flush) {
        for (var i = 0; i < 5; i++) {
          t.client.setEnabled(MediaKind.camera, false);
          t.client.setEnabled(MediaKind.camera, true);
        }
        flush(const Duration(seconds: 5));
        expect(t.phone.openCameras, 1);
        expect(t.client.state.local.camera, isTrue);
        expect(lastMuted(t, 'own-cam'), anyOf(isNull, containsPair('muted', false)));
        t.client.setEnabled(MediaKind.camera, false);
        flush(const Duration(seconds: 5));
        expect(t.phone.openCameras, 0);
        expect(t.client.state.local.camera, isFalse);
        expect(lastMuted(t, 'own-cam'), containsPair('muted', true));
      });
    });
  });

  group('the hand', () {
    List<Object?> hands(Joined t) => [for (final message in t.ofType('hand')) message['raised']];
    void tooFast(Joined t, Map<String, dynamic> hand) => t.refuse(hand['reqId'], 'RATE_LIMITED');

    test('raises and lowers the hand', () {
      timed((t, flush) {
        t.client.raiseHand(true);
        flush();
        expect(t.ofType('hand').single, allOf(containsPair('raised', true), containsPair('reqId', startsWith('hand-'))));
        // The state follows what the room says, not what was asked.
        expect(t.client.state.hands, isEmpty);
        t.socket.receive({'t': 'hand', 'participantId': ptc(1), 'raised': true});
        flush();
        expect(t.client.state.hands, [ptc(1)]);
        t.client.raiseHand(false);
        t.socket.receive({'t': 'hand', 'participantId': ptc(1), 'raised': false});
        flush(const Duration(seconds: 3));
        expect(hands(t), [true, false]);
        expect(t.client.state.hands, isEmpty);
      });
    });

    test('repeats the last hand one second after RATE_LIMITED', () {
      timed((t, flush) {
        t.client.raiseHand(true);
        flush();
        tooFast(t, t.ofType('hand').single);
        flush(second - const Duration(milliseconds: 1));
        expect(hands(t), [true]);
        flush(const Duration(milliseconds: 1));
        expect(hands(t), [true, true]);
        expect(t.ofType('hand').last['reqId'], isNot(t.ofType('hand').first['reqId']));
        flush(const Duration(seconds: 5));
        expect(hands(t), [true, true]); // once
      });
    });

    test('a refused raise followed by a lower sends the lower', () {
      timed((t, flush) {
        t.client.raiseHand(true);
        t.client.raiseHand(false);
        flush();
        for (final hand in t.ofType('hand')) {
          tooFast(t, hand);
        }
        flush(second);
        expect(hands(t), [true, false, false]); // one repetition for both refusals, of the last state asked
        flush(const Duration(seconds: 5));
        expect(hands(t), hasLength(3));
      });
    });

    test('says the hand again after a reconnection if the room never said it heard', () {
      timed((t, flush) {
        t.socket.drop();
        t.client.raiseHand(true); // nowhere to send it
        flush(reconnection);
        t.welcome(resumed: true);
        flush();
        expect(hands(t), [true]);
        t.socket.receive({'t': 'hand', 'participantId': ptc(1), 'raised': true});
        t.socket.drop();
        flush(reconnection);
        t.welcome(resumed: true);
        flush();
        expect(hands(t), isEmpty); // heard: nothing to say on this socket
      });
    });

    test('raiseHand outside a meeting does nothing', () async {
      final phone = FakePhone();
      final client =
          createNexoraClientWithPorts(server: 'https://meet.example.com', token: token, ports: phone.ports);
      client.raiseHand(true);
      await pumpEventQueue();
      expect(phone.sockets.all, isEmpty);

      final t = await Joined.withMicrophone();
      t.client.leave();
      await t.settle();
      final sent = t.sentOnLastSocket.length;
      t.client.raiseHand(true);
      await t.settle();
      expect(t.sentOnLastSocket, hasLength(sent));
    });
  });
}
