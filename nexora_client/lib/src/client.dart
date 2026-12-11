// The meeting client: signaling, publishing, receiving and speaking detection behind [NexoraClient], the only thing an
// app sees (the Nexora protocol; the web client's index.ts). Audio and camera both ways; a shared screen only comes
// in.
//
// The view. The app says what is on screen (`show`), and the room is asked for exactly that video, no more than five
// times a second. The first request of a stay, and of a new receiving connection, asks for no video: the audio starts
// by itself with it. What is on screen and whether the app is in sight outlive a session: they describe the app.
//
// A join is a session: its own socket, connections, microphone and timers. `leave()`, the room's `closed` or a final
// failure ends it, and the microphone is let go, also one that opens later. A new `join()` starts again from the
// initial state.
//
// The microphone and the camera. Each is asked for without waiting for the room, since the phone may take a while to
// answer. Before the welcome the client holds it; after it, it belongs to the publisher, which lets it go when nothing
// wants it. A request is tied to a token: turning the thing off cancels it, and what it brings is let go on arrival.
//
// The camera is only open while the app is in sight. Out of sight it is let go and the room told it is off, and it is
// owed: it opens again when the app is seen, unless the person, a host or the meeting's permissions turned it off
// meanwhile. The microphone is none of this.
//
// Nothing here logs: no token, SDP or chat ever reaches the console.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'ports.dart';
import 'publisher.dart';
import 'receiver.dart';
import 'signaling.dart';
import 'speaking.dart';
import 'state.dart';
import 'store.dart';
import 'view_plan.dart';

/// A meeting, as an app drives it.
abstract interface class NexoraClient {
  /// The meeting as it is now.
  MeetingState get state;

  /// Each new [state], from the moment of listening: the current one is not repeated.
  Stream<MeetingState> get changes;

  /// Joins, with the microphone on unless [audio] is false, and with the camera if [camera]. Completes once inside, or
  /// once out for good; [state] says which. While in a meeting, calling it again waits for the same.
  Future<void> join({bool audio = true, bool camera = false});

  void leave();

  /// Turns the microphone or the camera on or off. Nothing is turned on that the meeting does not allow this person
  /// ([mayUse]). A shared screen is not handled.
  Future<void> setEnabled(MediaKind kind, bool on);

  /// Looks through the other camera of the phone, if the camera is on and there is another.
  Future<void> flipCamera();

  /// Raises or lowers the hand. [MeetingState.hands] follows what the room answers.
  void raiseHand(bool raised);

  /// Call when the phone changes networks (Wi-Fi to mobile data, say): reconnects without waiting to notice.
  void networkChanged();

  /// What is on screen right now; the room is asked for exactly that video.
  void show(List<ViewTile> tiles);

  /// The video arriving of [participantId], or null. With one's own id and [MediaKind.camera], one's own camera while
  /// it is open. [changes] emits when it appears or goes.
  RemoteVideo? stream(String participantId, MediaKind kind);

  /// False while the app is out of sight: no video is asked for and the camera is let go; audio goes on.
  void setVisible(bool visible);
}

/// A client on the device [ports] describes. The nexora_flutter package has one ready for phones.
NexoraClient createNexoraClientWithPorts({
  required String server,
  required String token,
  required NexoraPorts ports,
}) =>
    _Client(server, token, ports);

/// Wait before sending again what the room refused as too frequent.
const _retryAfter = Duration(seconds: 1);

const _viewsPerSecond = 5;

/// Video the room could not give is asked again, waiting twice as long each time, up to this.
const _viewRetryMaxMs = 8000;

/// Refusals for budget in a row after which the receiving connection is what is in the way.
const _budgetRefusalsToReset = 3;

/// Receiving connections that keep breaking: `reset` and `view` wait up to this between rounds.
const _receiveResetMaxMs = 30000;

/// A break this long after the previous one starts the back-off again.
const _receiveCalm = Duration(seconds: 60);

const _sendable = [MediaKind.audio, MediaKind.camera];

/// Failures to publish that the person is told about; the others they caused or the client handles.
const _told = {
  PublishFailure.screenBusy: MediaErrorCode.screenBusy,
  PublishFailure.noAnswer: MediaErrorCode.noAnswer,
  PublishFailure.mediaUnavailable: MediaErrorCode.mediaUnavailable,
  PublishFailure.negotiationFailed: MediaErrorCode.negotiationFailed,
  PublishFailure.connectionFailed: MediaErrorCode.connectionFailed,
};

class _Client implements NexoraClient {
  _Client(this._server, this._token, this._ports);

  final String _server;
  final String _token;
  final NexoraPorts _ports;
  final _changes = StreamController<MeetingState>.broadcast();

  MeetingState _state = MeetingState.initial;
  _Session? _session;
  int _counter = 0;
  int _mediaErrors = 0;
  List<ViewTile> _tiles = const [];
  bool _visible = true;

  /// What `stream` gives of one's own camera: the same for as long as that camera is open.
  final _ownVideo = Expando<RemoteVideo>();

  @override
  MeetingState get state => _state;

  @override
  Stream<MeetingState> get changes => _changes.stream;

  @override
  Future<void> join({bool audio = true, bool camera = false}) {
    final current = _session;
    if (current != null && !current.done) return current.joined.future;
    _emit(MeetingState.initial.copyWith(phase: Phase.connecting));
    final _Session s;
    try {
      s = _start();
    } on FormatException {
      // a server address of no use
      _emit(_state.copyWith(
        phase: Phase.left,
        leftReason: () => LeftReason.error,
        errorCode: () => ErrorCode.unreachable,
      ));
      return Future.value();
    }
    _session = s;
    if (audio) unawaited(_open(s, MediaKind.audio));
    if (camera) _wantCamera(s);
    s.signaling.start();
    return s.joined.future;
  }

  @override
  void leave() {
    final s = _session;
    if (s == null || s.done) return;
    _send(s, {'t': 'leave'});
    _end(s, LeftReason.left, null);
  }

  @override
  Future<void> setEnabled(MediaKind kind, bool on) {
    final s = _session;
    if (!_sendable.contains(kind) || s == null || s.done) return Future.value();
    if (!on) {
      _turnOff(s, kind);
      return Future.value();
    }
    if (s.welcomed && !mayUse(_state, kind)) return Future.value();
    if (s.device(kind).source != null) return Future.value();
    if (kind == MediaKind.camera) return _wantCamera(s);
    return _open(s, kind);
  }

  @override
  Future<void> flipCamera() async {
    final s = _session;
    final camera = s?.device(MediaKind.camera).source;
    if (s == null || s.done || camera is! CameraHandle) return;
    try {
      await camera.flip();
    } catch (_) {
      return; // a phone with one camera
    }
    if (s.done) return;
    s.facing = camera.facing; // also if it was turned off meanwhile: it is how it opens next
    _updateLocal(s);
  }

  @override
  void raiseHand(bool raised) {
    final s = _session;
    if (s == null || s.done) return;
    s.hand = (raised: raised, heard: false);
    _sendHand(s);
  }

  @override
  void networkChanged() {
    final s = _session;
    if (s == null || s.done) return;
    if (s.welcomed) s.networkChanged = true;
    s.signaling.reconnectNow();
  }

  @override
  void show(List<ViewTile> tiles) {
    _tiles = List.unmodifiable(tiles);
    final s = _session;
    if (s != null) _syncView(s);
  }

  @override
  void setVisible(bool visible) {
    final changed = visible != _visible;
    _visible = visible;
    final s = _session;
    if (s == null) return;
    if (changed && !s.done) visible ? _seenAgain(s) : _outOfSight(s);
    _syncView(s);
  }

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) {
    final s = _session;
    if (s == null || s.done || kind == MediaKind.audio) return null;
    if (participantId == _state.self?.participantId) {
      final camera = s.device(MediaKind.camera).source;
      if (kind != MediaKind.camera || camera is! CameraHandle) return null;
      return _ownVideo[camera] ??= RemoteVideo(camera.track, camera.stream);
    }
    final wanted = kind == MediaKind.screen ? TrackKind.screen : TrackKind.camera;
    for (final track in _state.tracks) {
      if (track.participantId != participantId || track.kind != wanted) continue;
      final video = s.remote[track.trackId];
      if (video != null) return video;
    }
    return null;
  }

  // --- the session

  _Session _start() {
    final s = _Session();
    s.signaling = Signaling(
      server: _server,
      token: _token,
      openSocket: _ports.openSocket,
      probe: _ports.probe,
      onMessage: (message) {
        if (!s.done) _onMessage(s, message);
      },
      onDown: () {
        if (!s.done && _state.phase == Phase.joined) _emit(_state.copyWith(phase: Phase.reconnecting));
      },
      onGone: (reason, code) => _end(s, reason, code),
    );
    s.publisher = Publisher(
      send: (message) => _send(s, message),
      iceServers: () => s.iceServers,
      createPeerConnection: _ports.createPeerConnection,
      now: _ports.now,
      cameraPolicy: () => _state.media ?? legacyMediaPolicy,
      videoCodecs: _ports.videoCodecs,
      onDropped: (kind, failure) {
        s.device(kind).source = null;
        _tell(s, kind, failure);
        _updateLocal(s);
      },
    );
    s.receiver = Receiver(
      send: (message) => _send(s, message),
      iceServers: () => s.iceServers,
      createPeerConnection: _ports.createPeerConnection,
      onTrack: (trackId, video) => _onTrack(s, trackId, video),
      onBroken: () => _receiveBroken(s),
    );
    s.detector = SpeakingDetector(
      level: () => s.meter?.level() ?? 0,
      muted: () => !s.publisher.enabled(MediaKind.audio),
      onChange: (on) {
        s.speaking = on;
        _send(s, {'t': 'speaking', 'on': on});
      },
      now: _ports.now,
      thresholds: _ports.speaking,
    );
    return s;
  }

  void _end(_Session s, LeftReason reason, ErrorCode? code) {
    if (s.done) return;
    _tearDown(s);
    _emit(_state.copyWith(
      phase: Phase.left,
      leftReason: () => reason,
      errorCode: () => code,
      local: const LocalMedia(),
    ));
    s.finish();
  }

  void _tearDown(_Session s) {
    s.done = true;
    s.signaling.stop();
    s.detector.stop();
    s.meter?.close();
    s.meter = null;
    s.publisher.close();
    s.receiver.close();
    for (final device in s.devices.values) {
      device.request?.cancelled = true;
      device.request = null;
      final held = device.source;
      device.source = null;
      if (held != null && !s.welcomed) _letGo(held); // after the welcome it is the publisher's
    }
    for (final timer in s.timers) {
      timer.cancel();
    }
    s.timers.clear();
  }

  void _emit(MeetingState next) {
    if (identical(next, _state)) return;
    _state = next;
    _changes.add(next);
  }

  // --- sending

  bool _send(_Session s, Map<String, dynamic> message) => !s.done && s.signaling.send(message);

  String _nextReqId(String prefix) => '$prefix-${++_counter}';

  Timer _later(_Session s, Duration after, void Function() what) {
    late final Timer timer;
    timer = Timer(after, () {
      s.timers.remove(timer);
      if (!s.done) what();
    });
    s.timers.add(timer);
    return timer;
  }

  void _sendCapabilities(_Session s) => _send(s, {
        't': 'capabilities',
        'reqId': _nextReqId('cap'),
        'screenVp9': true,
        // Only to a room that announced a policy: one without would refuse the field.
        if (_state.media != null) 'mediaPolicy': mediaPolicyVersion,
      });

  // --- the view

  /// Asks the room for the video on screen, if that is not what was last asked, or anyway when [force].
  void _syncView(_Session s, {bool force = false}) {
    if (s.done || !s.welcomed || !identical(s, _session)) return;
    final view = s.view;
    if (force) view.force = true;
    if (view.paced != null) return; // it sends the latest when due
    final video = [
      for (final want in planWants(
        _tiles,
        _state.tracks,
        selfId: _state.self?.participantId ?? '',
        pageSize: _state.pageSize,
        hidden: !_visible,
        policy: _state.media,
      ))
        want.toJson(),
    ];
    final key = jsonEncode(video);
    if (!view.force && key == view.key) return;
    final now = _ports.now();
    const window = Duration(seconds: 1);
    view.times.removeWhere((at) => now.difference(at) >= window);
    if (view.times.length >= _viewsPerSecond) {
      view.paced = _later(s, view.times.first.add(window).difference(now), () {
        view.paced = null;
        _syncView(s);
      });
      return;
    }
    if (view.prime && video.isNotEmpty) {
      // Its reply and errors are ignored: the view right after replaces it.
      if (!_send(s, {'t': 'view', 'reqId': _nextReqId('view'), 'video': <Object>[]})) return;
      view.times.add(now);
    }
    final reqId = _nextReqId('view');
    if (!_send(s, {'t': 'view', 'reqId': reqId, 'video': video})) return; // the welcome sends it again
    view
      ..prime = false
      ..force = false
      ..key = key
      ..reqId = reqId
      ..times.add(now);
  }

  /// Sends the view again after [after], unless that is already due.
  void _retryView(_Session s, Duration after) {
    s.view.retry ??= _later(s, after, () {
      s.view.retry = null;
      _syncView(s, force: true);
    });
  }

  Duration _backOff(int tries) =>
      Duration(milliseconds: min(_retryAfter.inMilliseconds * (1 << min(tries - 1, 3)), _viewRetryMaxMs));

  /// The room says what it sends, and what of that last view it could not.
  void _onViewing(_Session s, Map<String, dynamic> message) {
    final reqId = message['reqId'];
    if (reqId != null && reqId != s.view.reqId) return; // a view since replaced it
    s.view.refusals = 0;
    if (message['video'] case final List<Object?> video) {
      final sent = {
        for (final entry in video)
          if (entry is Map) entry['trackId'],
      };
      s.receiver.forget([
        for (final track in _state.tracks)
          if (track.kind == TrackKind.camera || track.kind == TrackKind.screen)
            if (!sent.contains(track.trackId) && s.remote.containsKey(track.trackId)) track.trackId,
      ]);
    }
    final failed = message['failed'];
    if (failed is! List || failed.isEmpty) {
      s.view.failures = 0;
      return;
    }
    // Reported on its own (not the reply to a view): the room gave up the session and cannot fit the view on a new
    // one, most likely because the old one, kept alive by this connection, still counts. The connection goes.
    if (reqId == null && s.receiver.alive) return _receiveBroken(s);
    // The room no longer wants what failed: it is asked again, backing off.
    _retryView(s, _backOff(++s.view.failures));
  }

  void _onViewError(_Session s, String code) {
    if (code == 'RATE_LIMITED') return _retryView(s, _retryAfter);
    if (code != 'VIDEO_BUDGET_EXCEEDED') return;
    // The room may still hold what the last view dropped, or a session it gave up that this connection keeps alive.
    final refusals = ++s.view.refusals;
    if (refusals >= _budgetRefusalsToReset && s.receiver.alive) {
      s.view.refusals = 0;
      return _receiveBroken(s);
    }
    _retryView(s, _backOff(refusals));
  }

  void _onTrack(_Session s, String trackId, RemoteVideo? video) {
    if (s.done || !identical(s, _session)) return;
    if (video != null) {
      s.remote[trackId] = video;
    } else if (s.remote.remove(trackId) == null) {
      return;
    }
    _emit(_state.copyWith()); // what `stream` gives changed
  }

  // --- what the room says

  void _onMessage(_Session s, Map<String, dynamic> message) {
    switch (message['t']) {
      case 'welcome':
        _onWelcome(s, message);
        return;
      case 'published':
        s.sawPublished = true;
        unawaited(s.publisher.onPublished(message));
        return;
      case 'offer':
        s.sawOffer = true;
        unawaited(s.receiver.onOffer(message));
        return;
      case 'error':
        _onError(s, message);
        return;
      case 'command':
        // Off by a host: it is not owed, so nothing turns it on again.
        if (message['action'] == 'mute') _turnOff(s, MediaKind.audio);
        if (message['action'] == 'stopVideo') _turnOff(s, MediaKind.camera);
        return;
      case 'hand':
        // Whatever it says, the room heard: a host may have lowered it since.
        final hand = s.hand;
        if (hand != null && message['participantId'] == _state.self?.participantId) {
          s.hand = (raised: hand.raised, heard: true);
        }
      case 'viewing':
        _onViewing(s, message);
        return;
      case 'trackRemoved':
        if (message['trackId'] case final String trackId) {
          s.publisher.owns(trackId) ? s.publisher.forget([trackId]) : s.receiver.remove([trackId]);
        }
      case 'left':
        final who = message['participantId'];
        s.receiver.remove([
          for (final track in _state.tracks)
            if (track.participantId == who) track.trackId,
        ]);
    }
    _emit(reduce(_state, message));
    _keepToPermissions(s);
    _syncView(s);
  }

  void _onWelcome(_Session s, Map<String, dynamic> message) {
    final self = message['self'];
    final selfId = self is Map ? self['participantId'] : null;
    if (selfId is! String) {
      // A meeting we cannot find ourselves in: better out of it than half in, with a microphone open.
      _send(s, {'t': 'leave'});
      _end(s, LeftReason.error, ErrorCode.unreachable);
      return;
    }
    final first = !s.welcomed;
    s.welcomed = true;
    final iceServers = message['iceServers'];
    s.iceServers = _withTurn(iceServers is List ? iceServers : const [], s.iceServers);
    final networkChanged = s.networkChanged;
    s.networkChanged = false;
    final tracks = [
      if (message['tracks'] case final List<Object?> list)
        for (final track in list)
          if (track is Map) track,
    ];

    if (message['resumed'] == true) {
      // Still in the room. Own tracks the room lists and the publisher never heard of (a publish whose answer was
      // lost with the socket) make that session of no use: its sections are not ours to offer again. A client that was
      // just started has nothing the room's sessions could use either.
      final own = [for (final kind in _sendable) ?s.publisher.trackId(kind)];
      final unknownOwn = tracks.any((t) => t['participantId'] == selfId && !own.contains(t['trackId']));
      final sendingDead = first || unknownOwn || (s.sawPublished && !s.publisher.alive);
      final receivingDead = first || s.receiveResetOwed || (s.sawOffer && !s.receiver.alive);
      s.receiveResetOwed = false;
      // After a change of network the receiving side starts again even if it looks alive: only the room can offer.
      final restartReceiving = receivingDead || networkChanged;
      if (sendingDead || restartReceiving) {
        _resetConnections(s, sendingDead, restartReceiving, keepReceiver: !receivingDead);
      }
      if (!sendingDead) {
        s.publisher.resume();
        // No `trackRemoved` while we were away: what the welcome no longer lists is gone.
        final gone = [
          for (final trackId in own)
            if (!tracks.any((t) => t['trackId'] == trackId)) trackId,
        ];
        if (gone.isNotEmpty) {
          s.publisher.forget(gone);
        } else if (networkChanged) {
          unawaited(s.publisher.restartIce());
        }
      }
    } else {
      // A new stay: the room wants nothing yet, and the first view also starts the audio.
      s.view.prime = true;
      if (!first) {
        // Back after the room gave up on us: it forgot this participant and all it had.
        s.sawPublished = false;
        s.sawOffer = false;
        s.receiveResetOwed = false;
        s.publisher.reset();
        s.receiver.reset();
      }
    }
    // No `trackRemoved` while we were away either for what others had.
    final listed = {for (final track in tracks) track['trackId']};
    s.receiver.remove([
      for (final track in _state.tracks)
        if (track.participantId != selfId && !listed.contains(track.trackId)) track.trackId,
    ]);

    _emit(reduce(_state, message));
    _sendCapabilities(s);
    if (first) {
      // Both go to the publisher before it starts on either, so they travel in one offer.
      for (final kind in _sendable) {
        final device = s.device(kind);
        final held = device.source;
        if (held == null) continue;
        if (mayUse(_state, kind)) {
          unawaited(_publish(s, kind, held));
        } else {
          device.source = null;
          _letGo(held);
        }
      }
    }
    _keepToPermissions(s);
    if (s.hand?.heard == false) _sendHand(s); // asked while the socket was down, or lost with it
    if (s.speaking) _send(s, {'t': 'speaking', 'on': true});
    _syncView(s, force: true);
    _updateLocal(s);
    s.finish();
  }

  void _onError(_Session s, Map<String, dynamic> message) {
    final reqId = message['reqId'];
    final code = message['code'];
    if (reqId is! String || code is! String) return;
    if (reqId.startsWith('pub-')) return s.publisher.onError(reqId, code);
    // Whatever the error, the room may have given up the session of that answer.
    if (reqId.startsWith('ans-')) return s.receiver.refused(reqId);
    if (reqId.startsWith('view-')) {
      if (reqId == s.view.reqId) _onViewError(s, code);
      return;
    }
    if (code != 'RATE_LIMITED') return;
    if (reqId.startsWith('cap-')) {
      _later(s, _retryAfter, () => _sendCapabilities(s));
    } else if (reqId.startsWith('hand-')) {
      // The last state asked for, once, however many were refused meanwhile.
      s.handRetry ??= _later(s, _retryAfter, () {
        s.handRetry = null;
        _sendHand(s);
      });
    } else {
      // A `reset` the room did not hear: the connections start again once it does.
      final what = s.resets.remove(reqId);
      if (what == null) return;
      _later(s, _retryAfter, () {
        _resetConnections(s, what.sending, what.receiving);
        if (what.receiving) _syncView(s, force: true);
      });
    }
  }

  void _sendHand(_Session s) {
    final hand = s.hand;
    if (hand != null) _send(s, {'t': 'hand', 'reqId': _nextReqId('hand'), 'raised': hand.raised});
  }

  // --- the connections

  bool _sendReset(_Session s, bool sending, bool receiving) {
    final reqId = _nextReqId('rst');
    if (!_send(s, {'t': 'reset', 'reqId': reqId, 'publish': sending, 'receive': receiving})) return false;
    s.resets[reqId] = (sending: sending, receiving: receiving);
    if (s.resets.length > 16) s.resets.remove(s.resets.keys.first);
    return true;
  }

  /// Tells the room which connections are of no use and starts them again. The caller sends the view.
  /// [keepReceiver]: the receiving one did not break, and stays open until its replacement is offered.
  void _resetConnections(_Session s, bool sending, bool receiving, {bool keepReceiver = false}) {
    if (!_sendReset(s, sending, receiving) && receiving) s.receiveResetOwed = true;
    if (sending) {
      s.sawPublished = false;
      s.publisher.reset();
    }
    if (receiving) {
      s.sawOffer = false;
      s.view.prime = true;
      keepReceiver ? s.receiver.renew() : s.receiver.reset();
    }
  }

  /// The receiving connection broke, or the room refused an answer: `reset` and the view again, backing off.
  void _receiveBroken(_Session s) {
    s.receiver.reset();
    s.receiveResetOwed = true;
    final now = _ports.now();
    final last = s.brokeAt;
    s.breaks = last == null || now.difference(last) > _receiveCalm ? 1 : s.breaks + 1;
    s.brokeAt = now;
    if (s.resetTimer != null) return;
    if (s.breaks == 1) return _sendReceiveReset(s);
    final wait = min(_retryAfter.inMilliseconds * (1 << min(s.breaks - 2, 5)), _receiveResetMaxMs);
    s.resetTimer = _later(s, Duration(milliseconds: wait), () => _sendReceiveReset(s));
  }

  void _sendReceiveReset(_Session s) {
    s.resetTimer = null;
    if (!s.receiveResetOwed) return;
    if (!_sendReset(s, false, true)) return; // the welcome sends it
    s.receiveResetOwed = false;
    s.view.prime = true;
    _syncView(s, force: true);
  }

  // --- the microphone and the camera

  /// Asks the phone for the microphone or the camera, or waits for the request already made.
  Future<void> _open(_Session s, MediaKind kind) {
    final device = s.device(kind);
    final pending = device.request;
    if (pending != null) return pending.done;
    final request = device.request = _Request();
    return request.done = _receive(s, kind, request);
  }

  Future<MediaSource> _ask(_Session s, MediaKind kind) {
    if (kind == MediaKind.audio) return _ports.openMicrophone();
    final open = _ports.openCamera;
    if (open == null) throw const CameraException(CameraFailure.missing);
    return open(s.facing);
  }

  Future<void> _receive(_Session s, MediaKind kind, _Request request) async {
    final device = s.device(kind);
    final MediaSource source;
    try {
      source = await _ask(s, kind);
    } catch (error) {
      if (request.cancelled || s.done) return;
      device.request = null;
      if (kind == MediaKind.audio) {
        final denied = error is MicrophoneException && error.failure == MicrophoneFailure.denied;
        _emit(_state.copyWith(errorCode: () => denied ? ErrorCode.deviceDenied : ErrorCode.deviceMissing));
      } else {
        final denied = error is CameraException && error.failure == CameraFailure.denied;
        s.cameraOwed = false;
        _tellCode(s, kind, denied ? MediaErrorCode.deviceDenied : MediaErrorCode.deviceMissing);
        _updateLocal(s);
      }
      return;
    }
    if (request.cancelled || s.done) return _letGo(source);
    device.request = null;
    if (kind == MediaKind.camera) s.cameraOwed = false; // it is here
    if (kind == MediaKind.audio &&
        (_state.errorCode == ErrorCode.deviceDenied || _state.errorCode == ErrorCode.deviceMissing)) {
      _emit(_state.copyWith(errorCode: () => null));
    }
    if (!s.welcomed) {
      device.source = source; // published with the welcome
      _updateLocal(s);
    } else if (mayUse(_state, kind)) {
      device.source = source;
      await _publish(s, kind, source);
    } else {
      _letGo(source);
      _updateLocal(s);
    }
  }

  Future<void> _publish(_Session s, MediaKind kind, MediaSource source) async {
    final sent = s.publisher.enable(kind, source);
    _updateLocal(s);
    try {
      await sent;
    } on PublishException catch (error) {
      // refused: the publisher let it go
      final device = s.device(kind);
      if (identical(device.source, source)) device.source = null;
      _tell(s, kind, error.code);
    }
    _updateLocal(s);
  }

  /// Turns [kind] off. [owed]: only because the app is out of sight, so it comes back with it.
  void _turnOff(_Session s, MediaKind kind, {bool owed = false}) {
    final device = s.device(kind);
    device.request?.cancelled = true;
    device.request = null;
    final source = device.source;
    device.source = null;
    if (kind == MediaKind.camera) s.cameraOwed = owed;
    if (s.welcomed) {
      unawaited(s.publisher.disable(kind));
    } else if (source != null) {
      _letGo(source);
    }
    _updateLocal(s);
  }

  void _letGo(MediaSource source) {
    unawaited(Future.sync(source.release).catchError((Object _) {}));
  }

  /// [kind] could not be sent: the person hears of it when it is not of their making.
  void _tell(_Session s, MediaKind kind, PublishFailure? failure) {
    final code = _told[failure];
    if (code != null) _tellCode(s, kind, code);
  }

  void _tellCode(_Session s, MediaKind kind, MediaErrorCode code) {
    if (s.done || !identical(s, _session)) return;
    final error = MediaError(id: ++_mediaErrors, kind: kind, code: code);
    _emit(_state.copyWith(mediaErrors: Map.unmodifiable({..._state.mediaErrors, kind: error})));
  }

  /// What the meeting no longer lets this person send goes off, and is not owed.
  void _keepToPermissions(_Session s) {
    if (s.done || !s.welcomed || mayUse(_state, MediaKind.camera)) return;
    final device = s.device(MediaKind.camera);
    if (s.cameraOwed || device.source != null || device.request != null) _turnOff(s, MediaKind.camera);
  }

  // --- the camera and the app being in sight

  /// The person wants the camera on: it opens now if the app is in sight, and when it is seen if not.
  Future<void> _wantCamera(_Session s) {
    if (_visible) return _open(s, MediaKind.camera);
    s.cameraOwed = true;
    _updateLocal(s);
    return Future.value();
  }

  void _outOfSight(_Session s) {
    final device = s.device(MediaKind.camera);
    if (device.source != null || device.request != null) _turnOff(s, MediaKind.camera, owed: true);
  }

  /// The camera goes on again on the section it had. Tried on a phone against the real media server: after a minute
  /// without sending, what the camera sends arrives again, with nothing else done.
  void _seenAgain(_Session s) {
    if (!s.cameraOwed) return;
    if (s.welcomed && !mayUse(_state, MediaKind.camera)) {
      s.cameraOwed = false;
      return _updateLocal(s);
    }
    unawaited(_open(s, MediaKind.camera));
  }

  /// Brings [MeetingState.local] and the speaking detector in line with the microphone and the camera.
  void _updateLocal(_Session s) {
    if (s.done || !identical(s, _session)) return; // an earlier session must not touch the state of this one
    _syncSpeaking(s);
    bool on(MediaKind kind) => s.welcomed ? s.publisher.enabled(kind) : s.device(kind).source != null;
    final next = LocalMedia(
      audio: on(MediaKind.audio),
      camera: s.cameraOwed || on(MediaKind.camera),
      facing: s.facing,
    );
    // What `stream` gives of one's own camera changes with the camera, also when `local` does not.
    final shown = s.device(MediaKind.camera).source;
    final changed = !identical(shown, s.shownCamera);
    s.shownCamera = shown;
    // A failure explains why something is off: once that kind is on, there is nothing left to explain.
    final told = _state.mediaErrors;
    final standing = !told.keys.any(on)
        ? told
        : Map<MediaKind, MediaError>.unmodifiable({
            for (final MapEntry(:key, :value) in told.entries)
              if (!on(key)) key: value,
          });
    if (next != _state.local || !identical(standing, told)) {
      _emit(_state.copyWith(local: next, mediaErrors: standing));
    } else if (changed) {
      _emit(_state.copyWith());
    }
  }

  /// The meter lives as long as the microphone it measures.
  void _syncSpeaking(_Session s) {
    final microphone = s.publisher.enabled(MediaKind.audio) ? s.device(MediaKind.audio).source : null;
    if (identical(microphone, s.metered)) return;
    s.meter?.close();
    s.meter = null;
    s.metered = microphone;
    if (microphone == null) return s.detector.stop();
    try {
      s.meter = _ports.createMeter(s.publisher.stats);
    } catch (_) {
      // speaking detection never costs the microphone
    }
    s.detector.start();
  }
}

bool _isTurn(Object? server) {
  final urls = server is Map ? server['urls'] : null;
  return (urls is List ? urls : [urls]).any((url) => url is String && url.startsWith(RegExp('turns?:')));
}

/// The servers of a new welcome. If it brings no TURN server (the room could not get credentials just then), the ones
/// of before are kept: they may still be valid, and without them a strict network gets no media.
List<Object?> _withTurn(List<Object?> next, List<Object?> previous) =>
    next.any(_isTurn) ? next : [...next, ...previous.where(_isTurn)];

/// A request for the microphone or the camera that the phone has not answered.
class _Request {
  bool cancelled = false;
  late final Future<void> done;
}

/// The microphone, or the camera, of one session.
class _Device {
  /// The one held for the welcome, or the one given to the publisher.
  MediaSource? source;
  _Request? request;
}

class _Session {
  late final Signaling signaling;
  late final Publisher publisher;
  late final Receiver receiver;
  late final SpeakingDetector detector;

  final joined = Completer<void>();
  bool done = false;
  bool welcomed = false;
  List<Object?> iceServers = const [];

  final devices = {for (final kind in _sendable) kind: _Device()};

  _Device device(MediaKind kind) => devices[kind]!;

  /// Which way the camera looks, or will when it opens.
  CameraFacing facing = CameraFacing.front;

  /// The person has the camera on and it is not open: the app is out of sight, or it is being opened again.
  bool cameraOwed = false;

  /// Since when the app is out of sight.

  /// The camera `stream` last gave as one's own.
  MediaSource? shownCamera;

  LevelMeter? meter;
  MediaSource? metered;
  bool speaking = false;

  /// Whether the room may hold a sending or a receiving session of this client.
  bool sawPublished = false;
  bool sawOffer = false;

  /// The next welcome follows a change of network.
  bool networkChanged = false;

  /// A `reset` of the receiving side is due and has not gone out.
  bool receiveResetOwed = false;

  /// The hand last asked for, and whether the room has said anything of this person's hand since.
  ({bool raised, bool heard})? hand;
  Timer? handRetry;

  /// The `reset` messages sent, by reqId: one refused as too frequent is done again.
  final resets = <String, ({bool sending, bool receiving})>{};
  int breaks = 0;
  DateTime? brokeAt;
  Timer? resetTimer;

  /// What the receiving connection delivers, by the room's track id.
  final remote = <String, RemoteVideo>{};
  final view = _View();
  final timers = <Timer>{};

  void finish() {
    if (!joined.isCompleted) joined.complete();
  }
}

/// The `view` messages of one session.
class _View {
  /// The video of the last one sent, as it went, and its reqId.
  String? key;
  String? reqId;

  /// When those of the last second were sent.
  final times = <DateTime>[];

  /// Due when too many went out; sends whatever is on screen by then.
  Timer? paced;
  Timer? retry;
  bool force = false;

  /// The next one that asks for video goes after one that asks for none.
  bool prime = false;

  /// Refusals for budget in a row, and replies with failed video in a row.
  int refusals = 0;
  int failures = 0;
}
