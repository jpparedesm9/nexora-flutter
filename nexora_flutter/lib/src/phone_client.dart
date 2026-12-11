// The client plus what only a phone needs while it is in a meeting: watching the network and whether the app is in
// sight, and setting where the sound goes. They are given as functions, so that this can be tested without a phone.
import 'dart:async';

import 'package:nexora_client/nexora_client.dart';

class PhoneClient implements NexoraClient {
  PhoneClient(
    this._client, {
    required this._watchNetwork,
    required this._watchVisibility,
    required this._applyAudio,
  }) {
    _client.changes.listen(_follow);
  }

  final NexoraClient _client;

  /// Starts watching the network, and returns how to stop.
  final void Function() Function(void Function() onChange) _watchNetwork;
  final Future<void> Function(LocalMedia local) _applyAudio;

  /// Starts watching whether the app is in sight, and returns how to stop.
  final void Function() Function(void Function(bool visible) onChange) _watchVisibility;

  void Function()? _stopWatching;
  void Function()? _stopSeeing;

  /// Whether the audio session was last set to record; null outside a meeting.
  bool? _recording;
  Future<void> _audio = Future.value();

  @override
  MeetingState get state => _client.state;

  @override
  Stream<MeetingState> get changes => _client.changes;

  @override
  Future<void> join({bool audio = true, bool camera = false}) {
    final joined = _client.join(audio: audio, camera: camera);
    _follow(_client.state);
    return joined;
  }

  @override
  void leave() {
    _client.leave();
    _follow(_client.state);
  }

  @override
  Future<void> setEnabled(MediaKind kind, bool on) => _client.setEnabled(kind, on);

  @override
  Future<void> flipCamera() => _client.flipCamera();

  @override
  void raiseHand(bool raised) => _client.raiseHand(raised);

  @override
  void networkChanged() => _client.networkChanged();

  @override
  void show(List<ViewTile> tiles) => _client.show(tiles);

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) => _client.stream(participantId, kind);

  @override
  void setVisible(bool visible) => _client.setVisible(visible);

  /// Looks at the state as it is now: an event of the stream may arrive after a newer one was already seen.
  void _follow(MeetingState _) {
    final state = _client.state;
    if (state.phase == Phase.idle || state.phase == Phase.left) {
      _stopWatching?.call();
      _stopWatching = null;
      _stopSeeing?.call();
      _stopSeeing = null;
      _recording = null;
      return;
    }
    _stopWatching ??= _watchNetwork(_client.networkChanged);
    _stopSeeing ??= _watchVisibility(_client.setVisible);
    // While connecting without a microphone it may still be opening: setting a session that does not record would get
    // in its way.
    final local = state.local;
    if (local.audio == _recording || (state.phase == Phase.connecting && !local.audio)) return;
    _recording = local.audio;
    // One at a time, so that the last one wins. A failure here never takes the person out of the meeting.
    _audio = _audio.then((_) => _applyAudio(local)).catchError((Object _) {});
  }
}
