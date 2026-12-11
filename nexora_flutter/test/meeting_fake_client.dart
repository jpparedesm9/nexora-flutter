// A client a test drives by hand: it keeps what it was told to do.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:nexora_flutter/nexora_flutter.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

class FakeTrack implements MediaStreamTrack {
  FakeTrack(this.id);

  @override
  final String id;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeClient implements NexoraClient {
  @override
  MeetingState state = MeetingState.initial;

  // Not synchronous, like the real one.
  final _changes = StreamController<MeetingState>.broadcast();

  /// The `audio` of each join.
  final joins = <bool>[];
  final enabled = <(MediaKind, bool)>[];
  int leaves = 0;
  int flips = 0;
  final hands = <bool>[];
  final _videos = <(String, MediaKind), RemoteVideo>{};

  @override
  Stream<MeetingState> get changes => _changes.stream;

  void become(MeetingState next) {
    state = next;
    _changes.add(next);
  }

  void video(String participantId, MediaKind kind, String trackId) =>
      _videos[(participantId, kind)] = RemoteVideo(FakeTrack(trackId), null);

  @override
  Future<void> join({bool audio = true, bool camera = false}) async => joins.add(audio);

  @override
  void leave() {
    leaves++;
    become(state.copyWith(phase: Phase.left, leftReason: () => LeftReason.left));
  }

  @override
  Future<void> setEnabled(MediaKind kind, bool on) async => enabled.add((kind, on));

  @override
  Future<void> flipCamera() async => flips++;

  @override
  void raiseHand(bool raised) => hands.add(raised);

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) => _videos[(participantId, kind)];

  @override
  void show(List<ViewTile> tiles) {}

  @override
  void networkChanged() {}

  @override
  void setVisible(bool visible) {}
}

/// Draws the name of the video instead of the video.
Widget fakeSurface(
  BuildContext context,
  RemoteVideo video, {
  required bool cover,
  required bool mirror,
  required VoidCallback onFirstFrame,
}) {
  onFirstFrame();
  return Text('video:${video.track.id}');
}
