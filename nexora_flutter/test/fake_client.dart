// A client a test drives by hand: it keeps what it was asked to show, and gives the video it was handed.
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
  FakeClient(this.state);

  @override
  MeetingState state;

  final _changes = StreamController<MeetingState>.broadcast(sync: true);
  final shown = <List<ViewTile>>[];
  final _videos = <(String, MediaKind), RemoteVideo>{};

  @override
  Stream<MeetingState> get changes => _changes.stream;

  void become(MeetingState next) {
    state = next;
    _changes.add(next);
  }

  /// The video of someone arrives, or goes with null.
  void video(String participantId, MediaKind kind, String? trackId) {
    if (trackId == null) {
      _videos.remove((participantId, kind));
    } else {
      _videos[(participantId, kind)] = RemoteVideo(FakeTrack(trackId), null);
    }
    become(state.copyWith());
  }

  @override
  void show(List<ViewTile> tiles) => shown.add(tiles);

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) => _videos[(participantId, kind)];

  @override
  Future<void> join({bool audio = true, bool camera = false}) async {}

  @override
  void leave() {}

  @override
  Future<void> setEnabled(MediaKind kind, bool on) async {}

  @override
  Future<void> flipCamera() async {}

  @override
  void raiseHand(bool raised) {}

  @override
  void networkChanged() {}

  @override
  void setVisible(bool visible) {}
}

/// Draws the name of the video instead of the video, and says it drew a frame unless [frames] is false.
VideoSurfaceBuilder fakeSurface({bool frames = true}) =>
    (context, video, {required cover, required mirror, required onFirstFrame}) {
      if (frames) onFirstFrame();
      return Text('video:${video.track.id} ${cover ? 'cover' : 'contain'}${mirror ? ' mirrored' : ''}');
    };
