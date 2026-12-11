// What the phone layer adds around the client: the network watched and the audio session set while in a meeting.
import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show AppleAudioIOMode;
import 'package:nexora_flutter/nexora_flutter.dart';
import 'package:nexora_flutter/src/phone_client.dart';
import 'package:nexora_flutter/src/visibility.dart';

class FakeClient implements NexoraClient {
  @override
  MeetingState state = MeetingState.initial;

  final _changes = StreamController<MeetingState>.broadcast(sync: true);
  int networkChanges = 0;
  final asked = <(MediaKind, bool)>[];

  @override
  Stream<MeetingState> get changes => _changes.stream;

  void become(Phase phase, {bool audio = false}) {
    state = state.copyWith(phase: phase, local: LocalMedia(audio: audio));
    _changes.add(state);
  }

  @override
  Future<void> join({bool audio = true, bool camera = false}) async => become(Phase.connecting);

  @override
  Future<void> flipCamera() async {}

  @override
  void raiseHand(bool raised) {}

  @override
  void leave() => become(Phase.left);

  @override
  Future<void> setEnabled(MediaKind kind, bool on) async => asked.add((kind, on));

  @override
  void networkChanged() => networkChanges++;

  final video = <Object?>[];

  @override
  void show(List<ViewTile> tiles) => video.add(tiles);

  @override
  void setVisible(bool visible) => video.add(visible);

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) {
    video.add((participantId, kind));
    return null;
  }
}

void main() {
  late FakeClient inner;
  late PhoneClient client;

  /// Each watch of the network still running, by the way to report a change.
  late List<void Function()> watching;
  late List<bool> applied;

  /// Each watch of whether the app is in sight still running.
  late List<void Function(bool visible)> seeing;
  Completer<void>? applying;
  var failToApply = false;

  setUp(() {
    inner = FakeClient();
    watching = [];
    applied = [];
    seeing = [];
    applying = null;
    failToApply = false;
    client = PhoneClient(
      inner,
      watchVisibility: (onChange) {
        seeing.add(onChange);
        return () => seeing.remove(onChange);
      },
      watchNetwork: (onChange) {
        watching.add(onChange);
        return () => watching.remove(onChange);
      },
      applyAudio: (local) async {
        applied.add(local.audio);
        await applying?.future;
        if (failToApply) throw StateError('no audio session');
      },
    );
  });

  test('passes what is on screen, its visibility and the video straight on', () {
    final tiles = [const ViewTile(participantId: 'ptc_ana', kind: MediaKind.camera, width: 120, height: 90)];
    client
      ..show(tiles)
      ..setVisible(false);
    expect(client.stream('ptc_ana', MediaKind.camera), isNull);
    expect(inner.video, [tiles, false, ('ptc_ana', MediaKind.camera)]);
  });

  test('going out of sight tells the client, and coming back too; only while in the meeting', () async {
    expect(seeing, isEmpty);
    await client.join();
    seeing.single(false);
    seeing.single(true);
    expect(inner.video, [false, true]);
    client.leave();
    expect(seeing, isEmpty);
  });

  test('only a hidden or paused app is out of sight', () {
    expect(visibleIn(AppLifecycleState.resumed), isTrue);
    expect(visibleIn(AppLifecycleState.hidden), isFalse);
    expect(visibleIn(AppLifecycleState.paused), isFalse);
    expect(visibleIn(AppLifecycleState.inactive), isNull);
    expect(visibleIn(AppLifecycleState.detached), isNull);
  });

  test('watches the network while in the meeting, and no longer', () async {
    await client.join();
    expect(watching, hasLength(1));
    inner.become(Phase.joined, audio: true);
    inner.become(Phase.reconnecting, audio: true);
    expect(watching, hasLength(1));
    watching.single();
    expect(inner.networkChanges, 1);
    client.leave();
    expect(watching, isEmpty);
  });

  test('stops watching when the meeting ends by itself, and watches the next one', () async {
    await client.join();
    inner.become(Phase.joined);
    inner.become(Phase.left);
    expect(watching, isEmpty);
    await client.join();
    expect(watching, hasLength(1));
  });

  test('sets the audio session when inside, and each time the microphone goes on or off', () async {
    await client.join();
    await pumpEventQueue();
    expect(applied, isEmpty); // not while the phone may still be opening the microphone
    inner.become(Phase.joined, audio: true);
    await pumpEventQueue();
    inner.become(Phase.joined, audio: true);
    await pumpEventQueue();
    inner.become(Phase.joined);
    await pumpEventQueue();
    expect(applied, [true, false]);
    client.leave();
    await client.join();
    inner.become(Phase.joined);
    await pumpEventQueue();
    expect(applied, [true, false, false]);
  });

  test('sets it one change at a time, so the last one wins', () async {
    await client.join();
    applying = Completer<void>();
    inner.become(Phase.joined, audio: true);
    inner.become(Phase.joined);
    await pumpEventQueue();
    expect(applied, [true]);
    applying!.complete();
    await pumpEventQueue();
    expect(applied, [true, false]);
  });

  test('stays in the meeting when the audio session cannot be set', () async {
    failToApply = true;
    await client.join();
    inner.become(Phase.joined, audio: true);
    await pumpEventQueue();
    inner.become(Phase.joined);
    await pumpEventQueue();
    expect(applied, [true, false]);
    expect(client.state.phase, Phase.joined);
  });

  test('passes everything else on', () async {
    await client.setEnabled(MediaKind.audio, false);
    client.networkChanged();
    expect(inner.asked, [(MediaKind.audio, false)]);
    expect(inner.networkChanges, 1);
    final seen = <Phase>[];
    final subscription = client.changes.listen((state) => seen.add(state.phase));
    inner.become(Phase.joined);
    expect(seen, [Phase.joined]);
    expect(client.state.phase, Phase.joined);
    await subscription.cancel();
  });

  test('uses the recording audio mode only while the microphone is on', () {
    expect(audioModeFor(const LocalMedia(audio: true)), AppleAudioIOMode.localAndRemote);
    expect(audioModeFor(const LocalMedia()), AppleAudioIOMode.remoteOnly);
  });

  test('tells a microphone that is not there from one that was refused', () {
    expect(failureOf('Unable to getUserMedia: NotAllowedError'), MicrophoneFailure.denied);
    expect(failureOf('Unable to getUserMedia: NotFoundError'), MicrophoneFailure.missing);
    expect(failureOf(StateError('anything else')), MicrophoneFailure.denied);
  });

  test('cameraFailureOf tells a missing camera from a refusal', () {
    expect(cameraFailureOf('Unable to getUserMedia: NotAllowedError'), CameraFailure.denied);
    expect(cameraFailureOf('Unable to getUserMedia: NotFoundError'), CameraFailure.missing);
    expect(cameraFailureOf(StateError('anything else')), CameraFailure.denied);
  });

  test('takes soft speech for speech, at the levels measured on an iPhone', () {
    // Soft speech had a median of 0.054: the bar is at most half of that, so that its quieter moments still pass.
    expect(phoneSpeakingThresholds.on, inInclusiveRange(0.01, 0.054 / 2));
    expect(phoneSpeakingThresholds.off, phoneSpeakingThresholds.on / 2);
  });
}
