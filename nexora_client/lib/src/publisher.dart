// The sending side: one peer connection on which this client offers its microphone and its camera (the Nexora protocol,
// "Publicar"; the web client's publisher.ts).
//
// Model. `_wanted` is what the person wants on, by kind; `_slots` is the sections the connection carries, one per kind.
// A single queue reconciles the two, one operation at a time, so there is never more than one publish (or restart)
// waiting for the room. Turning something off does not wait for the queue: its sender is emptied and stops sending at
// once, then `muted` is sent.
//
// A source given to `enable` belongs to the publisher from then on: it is released as soon as nothing wants it.
// Turning it off releases it, so the phone stops showing that it is in use; turning it on takes a new one for the same
// sender.
//
// A connection carries one section per kind for its whole life, and what is wanted when it starts goes in one offer.
// A kind turned on later is added with a second offer. Whatever would need a section again (the room refused the
// offer, or removed the track) takes a new connection instead, on which everything wanted is published again: that
// spares a rollback that not every platform has.
//
// While the camera is published and on, its low layer is watched (low_layer.dart).
//
// In an offer the camera goes before the microphone, and is told its codecs before anything else is added:
// flutter_webrtc finds a transceiver by its mid, which is empty until negotiated, so with two of them new the
// preference would land on whichever came first.
//
// The room's answers are matched by `reqId` (all start with "pub-"); anything else, or anything after `reset` or
// `close`, is ignored. Nothing here logs.
import 'dart:async';
import 'dart:math';

import 'package:webrtc_interface/webrtc_interface.dart';

import 'codecs.dart';
import 'low_layer.dart';
import 'ports.dart';
import 'sdp.dart';
import 'state.dart';

/// Why something was not (or is no longer) published.
enum PublishFailure {
  invalidMessage,
  notAllowed,
  trackNotFound,
  rateLimited,
  screenBusy,
  mediaUnavailable,
  negotiationFailed,
  noAnswer,
  connectionFailed,
  closed,
}

class PublishException implements Exception {
  const PublishException(this.code);

  final PublishFailure code;

  @override
  String toString() => 'PublishException(${code.name})';
}

/// How long a failed connection has to recover with an ICE restart before it is replaced.
const _iceRecovery = Duration(seconds: 10);

/// Connections that fail in a row without ever connecting (a network that blocks media): the first is replaced at once,
/// each next one waits this, doubling up to [_iceBackoffMaxMs], and after [_maxIceFailures] what was wanted is given
/// up rather than churning media sessions forever.
const _iceBackoffMs = 7500;
const _iceBackoffMaxMs = 60000;
const _maxIceFailures = 5;

/// How long the room has to answer a publish or restart.
const _answerWithin = Duration(seconds: 15);

/// Wait before sending again what the room refused as too frequent.
const _retryAfter = Duration(seconds: 1);

/// Reconciliation steps in one queued pass; more is retried a second later.
const _maxSteps = 32;

/// Messages per type and window, below the room's per-second limits with a margin.
const _window = Duration(milliseconds: 1200);

enum _Paced {
  publish(4),
  muted(2),
  restart(2),
  reset(8);

  const _Paced(this.limit);

  final int limit;
}

/// How often the low layer of the camera is measured.
const _lowLayerEvery = Duration(seconds: 1);

/// The order of the sections of one offer.
const _offerOrder = [MediaKind.camera, MediaKind.audio];

const _restartConstraints = <String, dynamic>{
  // flutter_webrtc ignores any other form of this.
  'mandatory': {'IceRestart': true},
  'optional': <Object>[],
};

class Publisher {
  Publisher({
    required this._send,
    required this._iceServers,
    required this._createPeerConnection,
    required this._now,
    this._cameraPolicy,
    this._videoCodecs,
    this._onDropped,
  });

  /// False when the socket is down: the message is lost and the publisher tries again after `resume`.
  final bool Function(Map<String, dynamic> message) _send;

  /// Read each time a connection is created (TURN credentials expire).
  final List<Object?> Function() _iceServers;
  final CreatePeerConnection _createPeerConnection;
  final DateTime Function() _now;

  /// The layers a camera is sent in, read when its section is added. Without it, [legacyMediaPolicy].
  final MediaPolicy Function()? _cameraPolicy;

  /// Without it the phone keeps its own order of codecs.
  final VideoCodecs? _videoCodecs;

  /// Something went off without `disable`: the room removed it (null), would not open it, or it could not be
  /// published again on a new connection. A refusal of an `enable` still pending fails that call instead.
  final void Function(MediaKind kind, PublishFailure? code)? _onDropped;

  RTCPeerConnection? _pc;
  RTCPeerConnectionState? _state;
  final _slots = <MediaKind, _Slot>{};
  final _wanted = <MediaKind, MediaSource>{};

  /// The kinds this connection was given a section for.
  final _had = <MediaKind>{};
  int _epoch = 0; // grows with `reset` and `close`: operations started before stop touching anything
  bool _closed = false;

  /// A publish was sent on this connection, so the room may hold a media session for it.
  bool _sessionMayExist = false;

  /// A message could not be sent: new offers wait for `resume`.
  bool _stalled = false;
  bool _resetUnsent = false;
  bool _replaceWanted = false;
  bool _restartWanted = false;

  /// The restart asked for goes ahead even if the connection looks fine: the network under it changed.
  bool _restartForced = false;
  String? _restartReq;
  Timer? _iceTimer;

  /// Connections that failed in a row, none connecting in between.
  int _iceFailures = 0;

  Timer? _mutedTimer;

  /// The camera section whose low layer is being watched, and what watches it.
  _Slot? _lowSlot;
  Timer? _lowTimer;

  int _counter = 0;
  final _timers = <Timer>{};
  final _waiters = <String, void Function(_Reply)>{};
  final _sentAt = <_Paced, List<DateTime>>{};

  /// Messages that get no answer unless refused: a `muted` (with its track) or a `reset` (without).
  final _fired = <String, ({String? trackId, bool muted})>{};
  final _outcomes = <MediaSource, Completer<void>>{};
  final _released = Expando<bool>();
  Future<void> _tail = Future.value();
  Future<void>? _queued;

  /// Whether [kind] is wanted on (published or on its way).
  bool enabled(MediaKind kind) => _wanted.containsKey(kind);

  /// The room's id of what is published of [kind].
  String? trackId(MediaKind kind) => _slots[kind]?.trackId;

  /// Whether [trackId] is something this connection publishes.
  bool owns(String trackId) => _slotOf(trackId) != null;

  /// The sender of [kind], once it is published.
  RTCRtpSender? sender(MediaKind kind) {
    final slot = _slots[kind];
    return slot?.trackId == null ? null : slot?.transceiver.sender;
  }

  bool get alive =>
      _pc != null &&
      _state != RTCPeerConnectionState.RTCPeerConnectionStateFailed &&
      _state != RTCPeerConnectionState.RTCPeerConnectionStateClosed;

  /// Publishes [source] as [kind] (the microphone or the camera), or puts it on the sender there already is. Completes
  /// once it is sent; fails with a [PublishException].
  Future<void> enable(MediaKind kind, MediaSource source) {
    if (!_offerOrder.contains(kind)) throw ArgumentError.value(kind, 'kind', 'not carried by this connection');
    if (_closed) {
      _release(source);
      return Future.error(const PublishException(PublishFailure.closed));
    }
    final previous = _wanted[kind];
    if (identical(previous, source)) {
      _schedule();
      return _outcomes[source]?.future ?? Future.value();
    }
    _wanted[kind] = source;
    final outcome = Completer<void>();
    outcome.future.ignore(); // a caller that does not wait is not an unhandled error
    _outcomes[source] = outcome;
    if (previous != null) _settle(previous, null);
    if (_applyNow(kind) == null) {
      if (previous != null) _release(previous);
      _schedule();
    }
    return outcome.future;
  }

  /// Turns [kind] off: its sender is emptied, the room is told and the source is released.
  Future<void> disable(MediaKind kind) {
    if (_closed) return Future.value();
    final previous = _wanted.remove(kind);
    if (previous != null) _settle(previous, null);
    final now = _applyNow(kind);
    if (now != null) return now;
    if (previous != null) _release(previous);
    return _schedule();
  }

  /// The room's answer to a publish or restart. Completes once it has been applied.
  Future<void> onPublished(Map<String, dynamic> message) {
    final reqId = message['reqId'];
    if (_closed || reqId is! String || !_waiters.containsKey(reqId)) return Future.value();
    final processed = Completer<void>();
    _answer(reqId, _Published(message, processed.complete));
    return processed.future;
  }

  /// The room refused the message sent with [reqId].
  void onError(String? reqId, String code) {
    if (_closed || reqId == null || _answer(reqId, _Refused(code))) return;
    final what = _fired.remove(reqId);
    if (what == null) return;
    final trackId = what.trackId;
    if (trackId == null) {
      if (code != 'RATE_LIMITED') return;
      _resetUnsent = true; // the room did not forget the session: ask again
      _later(_retryAfter, _schedule);
    } else if (code == 'RATE_LIMITED') {
      _slotOf(trackId)?.roomMuted = null;
      _later(_retryAfter, () {
        _slotOf(trackId)?.mutedForced = true;
        _syncMuted();
      });
    } else if (code == 'NOT_ALLOWED' && !what.muted) {
      _refuseUnmute(trackId);
    }
  }

  /// The room removed tracks of ours.
  void forget(List<String> trackIds) {
    if (_closed) return;
    for (final slot in [..._slots.values]) {
      if (!trackIds.contains(slot.trackId)) continue;
      final source = _emptySlot(slot.kind);
      unawaited(_put(slot, null));
      if (_wanted.containsKey(slot.kind)) _drop(slot.kind, null);
      if (source != null) _release(source);
    }
    _schedule();
  }

  /// The connection is of no use (the caller tells the room): a new one, publishing again what is wanted.
  void reset() {
    if (_closed) return;
    _epoch++;
    // A new queue: what the old connection was asked may never settle.
    _tail = Future.value();
    _queued = null;
    _abandonAnswers();
    _stalled = false;
    _resetUnsent = false;
    _replaceWanted = false;
    _iceFailures = 0;
    _fired.removeWhere((_, what) => what.trackId == null); // the caller sent its own reset
    _mutedTimer?.cancel();
    _mutedTimer = null;
    _dropConnection();
    _schedule();
  }

  /// The socket is back and the connection alive: sends again what could not be sent and gives up answers that were due.
  void resume() {
    if (_closed) return;
    _abandonAnswers(); // due on the old socket: they will not come
    _stalled = false;
    for (final slot in _slots.values) {
      slot.mutedForced = true;
    }
    _syncMuted();
    _schedule();
  }

  /// The network changed: restarts ICE, whatever the connection says of itself.
  Future<void> restartIce() {
    if (_closed || _pc == null) return Future.value();
    _restartWanted = true;
    _restartForced = true;
    return _schedule();
  }

  /// The current connection's statistics; empty without one or when they cannot be read.
  Future<List<StatsReport>> stats() async {
    final pc = _pc;
    if (pc == null) return const [];
    try {
      return await pc.getStats();
    } catch (_) {
      return const [];
    }
  }

  /// Releases what was on and closes the connection. Sends nothing.
  void close() {
    if (_closed) return;
    _closed = true;
    _epoch++;
    _abandonAnswers();
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _mutedTimer?.cancel();
    final wanted = [..._wanted.values];
    _wanted.clear();
    _dropConnection();
    for (final outcome in _outcomes.values) {
      outcome.completeError(const PublishException(PublishFailure.closed));
    }
    _outcomes.clear();
    wanted.forEach(_release);
  }

  bool _live(int epoch) => !_closed && epoch == _epoch;

  String _nextReqId() => 'pub-${++_counter}';

  void _later(Duration after, void Function() what) {
    late final Timer timer;
    timer = Timer(after, () {
      _timers.remove(timer);
      what();
    });
    _timers.add(timer);
  }

  Future<void> _sleep(Duration duration) {
    final done = Completer<void>();
    _later(duration, done.complete);
    return done.future;
  }

  // --- pacing

  Duration _waitFor(_Paced type) {
    final now = _now();
    final recent = _sentAt[type] ??= [];
    recent.removeWhere((at) => now.difference(at) >= _window);
    return recent.length < type.limit ? Duration.zero : recent.first.add(_window).difference(now);
  }

  void _noteSent(_Paced type) => (_sentAt[type] ??= []).add(_now());

  Future<void> _pace(_Paced type) async {
    for (var wait = _waitFor(type); wait > Duration.zero; wait = _waitFor(type)) {
      await _sleep(wait);
    }
  }

  // --- what is sent

  _Slot? _slotOf(String trackId) => _slots.values.where((slot) => slot.trackId == trackId).firstOrNull;

  /// Releases [source], once, unless it is still wanted or carried.
  void _release(MediaSource source) {
    if (_released[source] == true ||
        _wanted.values.any((wanted) => identical(wanted, source)) ||
        _slots.values.any((slot) => identical(slot.source, source))) {
      return;
    }
    _released[source] = true;
    unawaited(source.release().catchError((Object _) {}));
  }

  void _settle(MediaSource source, PublishFailure? failure) {
    final outcome = _outcomes.remove(source);
    if (outcome == null) return;
    if (failure == null) {
      outcome.complete();
    } else {
      outcome.completeError(PublishException(failure));
    }
  }

  /// The room refused or lost [kind]: it is no longer wanted, and whoever waits is told.
  void _drop(MediaKind kind, PublishFailure? failure) {
    final source = _wanted.remove(kind);
    if (source == null) return;
    if (_outcomes.containsKey(source)) {
      _settle(source, failure ?? PublishFailure.mediaUnavailable);
    } else {
      _onDropped?.call(kind, failure);
    }
    _release(source);
  }

  void _dropAll(Iterable<MediaKind> kinds, PublishFailure failure) {
    for (final kind in [...kinds]) {
      _drop(kind, failure);
    }
  }

  /// Takes the section of [kind] away, and returns what it carried.
  MediaSource? _emptySlot(MediaKind kind) {
    final slot = _slots.remove(kind);
    final source = slot?.source;
    slot?.source = null;
    _watchLowLayer();
    return source;
  }

  Future<void> _put(_Slot slot, MediaStreamTrack? track) async {
    try {
      await slot.transceiver.sender.replaceTrack(track);
      await _setSending(slot);
    } catch (_) {
      // a closed connection: nothing is sent either way
    }
  }

  /// Switches the encodings off while the sender carries nothing, and on again with a track. A phone left with an
  /// empty sender goes on sending silence, which the room pays to carry. It follows what the slot carries by now, so
  /// that of two changes close together the last one stands.
  Future<void> _setSending(_Slot slot) async {
    final sender = slot.transceiver.sender;
    final parameters = sender.parameters;
    final encodings = parameters.encodings;
    if (encodings == null || encodings.isEmpty) return;
    for (final encoding in encodings) {
      encoding.active = slot.source != null;
    }
    await sender.setParameters(parameters);
  }

  /// Puts what is wanted of [kind] on the sender there already is. Null if there is none.
  Future<void>? _applyNow(MediaKind kind) {
    final slot = _slots[kind];
    if (slot == null) return null;
    final want = _wanted[kind];
    final old = slot.source;
    if (identical(want, old)) return Future.value();
    slot.source = want;
    _watchLowLayer();
    final done = _put(slot, want?.track).then((_) {
      if (old != null) _release(old);
      if (want != null && slot.trackId != null && identical(_slots[kind], slot) && identical(slot.source, want)) {
        _settle(want, null);
      }
    });
    _syncMuted();
    return done;
  }

  // --- muted

  /// Tells the room what is on and what is off, where it does not know it yet, within the rate.
  void _syncMuted() {
    if (_mutedTimer != null || _closed) return;
    for (final slot in _slots.values) {
      final trackId = slot.trackId;
      if (trackId == null) continue;
      final muted = slot.source == null;
      if (!slot.mutedForced && slot.roomMuted == muted) continue;
      final wait = _waitFor(_Paced.muted);
      if (wait > Duration.zero) {
        _mutedTimer = Timer(wait, () {
          _mutedTimer = null;
          _syncMuted();
        });
        return;
      }
      final reqId = _nextReqId();
      if (!_send({'t': 'muted', 'reqId': reqId, 'trackId': trackId, 'muted': muted})) return; // `resume` tries again
      _noteSent(_Paced.muted);
      slot.mutedForced = false;
      slot.roomMuted = muted;
      _remember(reqId, (trackId: trackId, muted: muted));
    }
  }

  /// The room would not turn it on: it is turned off here too.
  void _refuseUnmute(String trackId) {
    final slot = _slotOf(trackId);
    if (slot == null) return;
    slot.roomMuted = true;
    final source = slot.source;
    if (source == null) return;
    slot.source = null;
    _watchLowLayer();
    unawaited(_put(slot, null));
    if (identical(_wanted[slot.kind], source)) _drop(slot.kind, PublishFailure.notAllowed);
    _release(source);
  }

  // --- the low layer

  /// Watches the low layer of the camera while it is published and on, and stops when it is not. A section keeps its
  /// count of what was already done to it, since that is never undone.
  void _watchLowLayer() {
    final slot = _slots[MediaKind.camera];
    final on = !_closed && slot != null && slot.trackId != null && slot.source != null && slot.low?.done != true;
    if (on && identical(slot, _lowSlot)) return;
    _lowTimer?.cancel();
    _lowTimer = null;
    _lowSlot?.low?.read(null, _now()); // what comes after a pause has nothing to compare with
    _lowSlot = null;
    if (!on) return;
    final limit = (_cameraPolicy ?? () => legacyMediaPolicy)().layers[Rid.c]?.kbps;
    if (limit == null) return;
    final watch = slot.low ??= LowLayerWatch(limitKbps: limit);
    _lowSlot = slot;
    var busy = false;
    _lowTimer = Timer.periodic(_lowLayerEvery, (_) async {
      if (busy) return;
      busy = true;
      try {
        final bytes = lowLayerBytes(await stats());
        if (!identical(_lowSlot, slot)) return;
        final scale = watch.read(bytes, _now());
        if (scale != null && !await _scaleLowLayer(slot, scale)) watch.refused();
        if (watch.done) _watchLowLayer();
      } finally {
        busy = false;
      }
    });
  }

  /// False if the phone would not take it.
  Future<bool> _scaleLowLayer(_Slot slot, int scale) async {
    try {
      final sender = slot.transceiver.sender;
      final parameters = sender.parameters;
      final low = parameters.encodings?.where((encoding) => encoding.rid == Rid.c.name).firstOrNull;
      if (low == null) return true; // a sender without layers: nothing to scale
      low.scaleResolutionDownBy = scale.toDouble();
      return await sender.setParameters(parameters);
    } catch (_) {
      return false;
    }
  }

  void _remember(String reqId, ({String? trackId, bool muted}) what) {
    _fired[reqId] = what;
    if (_fired.length > 64) _fired.remove(_fired.keys.first);
  }

  // --- the connection

  /// The current connection, creating it if there is none. Null if it was no longer wanted by the time it was created.
  Future<RTCPeerConnection?> _connection(int epoch) async {
    final current = _pc;
    if (current != null) return current;
    final pc = await _createPeerConnection({
      'iceServers': _iceServers(),
      'bundlePolicy': 'max-bundle',
      'sdpSemantics': 'unified-plan',
    });
    if (!_live(epoch)) {
      _discard(pc);
      return null;
    }
    pc.onConnectionState = (state) {
      if (!identical(_pc, pc)) return;
      _state = state;
      _watch(pc);
    };
    _state = null;
    return _pc = pc;
  }

  void _clearIce() {
    _iceTimer?.cancel();
    _iceTimer = null;
  }

  void _watch(RTCPeerConnection pc) {
    if (_state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      _iceFailures = 0;
      _clearIce();
      return;
    }
    if (_state != RTCPeerConnectionState.RTCPeerConnectionStateFailed || _iceTimer != null) return;
    _restartWanted = true;
    _schedule();
    bool unrecovered() => identical(_pc, pc) && _state != RTCPeerConnectionState.RTCPeerConnectionStateConnected;
    _iceTimer = Timer(_iceRecovery, () {
      _iceTimer = null;
      if (!unrecovered()) return;
      _iceFailures++;
      if (_iceFailures >= _maxIceFailures) return _giveUp();
      if (_iceFailures == 1) return _replaceFailed();
      final wait = min(_iceBackoffMs * (1 << (_iceFailures - 2)), _iceBackoffMaxMs);
      _iceTimer = Timer(Duration(milliseconds: wait), () {
        _iceTimer = null;
        if (unrecovered()) _replaceFailed();
      });
    });
  }

  void _replaceFailed() {
    _replaceWanted = true;
    final restart = _restartReq;
    if (restart != null) _answer(restart, const _Lost());
    _schedule();
  }

  /// Too many connections failed: what was wanted is given up, and the room told to forget the last one.
  void _giveUp() {
    _iceFailures = 0;
    _dropAll(_wanted.keys, PublishFailure.connectionFailed);
    _replaceFailed();
  }

  /// Forgets the connection and what it carried; what is wanted stays wanted.
  void _dropConnection() {
    final old = _pc;
    _pc = null;
    _state = null;
    _clearIce();
    _sessionMayExist = false;
    _restartWanted = false;
    _restartForced = false;
    final carried = [for (final kind in [..._slots.keys]) ?_emptySlot(kind)];
    _had.clear();
    if (old != null) {
      old.onConnectionState = null;
      _discard(old);
    }
    carried.forEach(_release);
  }

  /// Closes a connection and frees what the phone holds for it.
  void _discard(RTCPeerConnection pc) {
    unawaited(Future.sync(() async {
      await pc.close();
      await pc.dispose();
    }).catchError((Object _) {})); // already closed
  }

  /// `reset` of the sending side (when the room may hold a session), and a new connection on the next publish.
  Future<void> _replaceConnection(int epoch) async {
    _replaceWanted = false;
    if (_sessionMayExist || _resetUnsent) {
      await _pace(_Paced.reset);
      if (!_live(epoch)) return;
      final reqId = _nextReqId();
      if (_send({'t': 'reset', 'reqId': reqId, 'publish': true, 'receive': false})) {
        _noteSent(_Paced.reset);
        _remember(reqId, (trackId: null, muted: false));
        _resetUnsent = false;
      } else {
        _resetUnsent = true;
        _stalled = true;
      }
    }
    _dropConnection();
  }

  // --- answers

  Future<_Reply> _expect(String reqId) {
    final reply = Completer<_Reply>();
    final timer = Timer(_answerWithin, () => _answer(reqId, const _Timeout()));
    _waiters[reqId] = (r) {
      timer.cancel();
      reply.complete(r);
    };
    return reply.future;
  }

  bool _answer(String reqId, _Reply reply) {
    final waiter = _waiters.remove(reqId);
    if (waiter == null) return false;
    waiter(reply);
    return true;
  }

  void _abandonAnswers() {
    for (final reqId in [..._waiters.keys]) {
      _answer(reqId, const _Lost());
    }
  }

  // --- the queue

  Future<void> _schedule() {
    final queued = _queued;
    if (queued != null) return queued;
    return _queued = _tail = _tail.then((_) async {
      _queued = null;
      try {
        await _reconcile();
      } catch (_) {
        // a call to the phone failed in a way not handled below: the next pass starts from the state as it is
      }
    });
  }

  /// What is wanted and has no section, in the order of an offer.
  List<MediaKind> _missing() => [
        for (final kind in _offerOrder)
          if (_wanted.containsKey(kind) && !_slots.containsKey(kind)) kind,
      ];

  Future<void> _reconcile() async {
    final epoch = _epoch;
    for (var step = 0; step < _maxSteps; step++) {
      if (!_live(epoch)) return;
      for (final kind in [..._slots.keys]) {
        if (_slots[kind]?.trackId != null) await _applyNow(kind);
      }
      if (!_live(epoch) || _stalled) return;
      if (_replaceWanted || _resetUnsent) {
        await _replaceConnection(epoch);
      } else if (_restartWanted) {
        _restartWanted = false;
        await _restart(epoch);
      } else {
        final missing = _missing();
        if (missing.isEmpty) return;
        if (missing.any(_had.contains)) {
          _replaceWanted = true; // this connection already had its section of that kind
        } else {
          await _publish(epoch);
        }
      }
    }
    _later(_retryAfter, _schedule);
  }

  Future<RTCRtpTransceiver> _addSection(RTCPeerConnection pc, MediaKind kind, MediaSource source) {
    if (kind == MediaKind.audio) {
      return pc.addTransceiver(
        track: source.track,
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendOnly),
      );
    }
    final policy = (_cameraPolicy ?? () => legacyMediaPolicy)();
    final stream = source is CameraHandle ? source.stream : null;
    return pc.addTransceiver(
      track: source.track,
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(
        direction: TransceiverDirection.SendOnly,
        streams: stream == null ? null : [stream],
        sendEncodings: [
          for (final rid in Rid.values)
            if (policy.layers[rid] case final layer?)
              RTCRtpEncoding(
                rid: rid.name,
                active: true,
                maxBitrate: layer.kbps * 1000,
                scaleResolutionDownBy: layer.scale.toDouble(),
                maxFramerate: policy.maxFps,
              ),
        ],
      ),
    );
  }

  /// Asks for VP8, the codec whose layers the room handles. A phone that cannot say what it has keeps its own order,
  /// and the room says so if it cannot take it.
  Future<void> _preferVp8(RTCRtpTransceiver transceiver) async {
    final read = _videoCodecs;
    if (read == null) return;
    try {
      final codecs = await read();
      final order = vp8First(codecs.sends, codecs.receives, (codec) => (codec.mimeType, codec.sdpFmtpLine));
      if (order.isNotEmpty) await transceiver.setCodecPreferences(order);
    } catch (_) {
      // as it comes
    }
  }

  /// An offer that failed before the media server heard of it cannot be taken back. A connection that carried nothing
  /// else just goes; one that did is replaced, and what it carried is published again.
  void _takeBack(bool first, List<_Slot> added) {
    if (first) {
      _dropConnection();
    } else {
      _abandon(added);
    }
  }

  /// One offer with a section for each kind that is wanted and has none.
  Future<void> _publish(int epoch) async {
    await _pace(_Paced.publish);
    if (!_live(epoch)) return;
    var kinds = _missing();
    if (kinds.isEmpty || kinds.any(_had.contains)) return;
    final first = !_sessionMayExist;
    final added = <_Slot>[];
    final RTCPeerConnection pc;
    final String sdp;
    final List<String> mids;
    try {
      final connection = await _connection(epoch);
      if (connection == null) return;
      pc = connection;
      kinds = _missing(); // one may have been turned off meanwhile
      for (final kind in kinds) {
        final source = _wanted[kind];
        if (source == null) continue;
        final transceiver = await _addSection(pc, kind, source);
        if (!_live(epoch)) return;
        _had.add(kind);
        added.add(_slots[kind] = _Slot(kind, transceiver, source));
        unawaited(_applyNow(kind)); // it may have been turned off or changed while the section was added
        if (kind == MediaKind.camera) {
          await _preferVp8(transceiver); // before any other section is added
          if (!_live(epoch)) return;
        }
      }
      if (added.isEmpty) return;
      final offer = await pc.createOffer({});
      if (!_live(epoch)) return;
      await pc.setLocalDescription(RTCSessionDescription(withDtx(offer.sdp ?? ''), 'offer'));
      sdp = (await pc.getLocalDescription())?.sdp ?? '';
      // A section gets its mid with the local description, and only a fresh look shows it. The new ones are the last.
      final all = await pc.getTransceivers();
      mids = [for (final transceiver in all.sublist(all.length - added.length)) transceiver.mid];
    } catch (_) {
      if (!_live(epoch)) return;
      _takeBack(first, added);
      _dropAll(kinds, PublishFailure.negotiationFailed);
      return;
    }
    if (!_live(epoch)) return;

    final reqId = _nextReqId();
    final reply = _expect(reqId);
    final message = {
      't': 'publish',
      'reqId': reqId,
      'sdp': sdp,
      'tracks': [
        for (final (index, slot) in added.indexed) {'mid': mids[index], 'kind': slot.kind.name},
      ],
    };
    if (!_send(message)) {
      _answer(reqId, const _Lost());
      _takeBack(first, added); // what is wanted stays wanted and is offered again after `resume`
      _stalled = true;
      return;
    }
    _noteSent(_Paced.publish);
    _sessionMayExist = true;
    final r = await reply;
    if (!_live(epoch)) {
      if (r is _Published) r.done();
      return;
    }

    final offered = [for (final slot in added) slot.kind];
    switch (r) {
      case _Published():
        await _confirm(epoch, pc, added, mids, r);
      case _Refused(code: 'RATE_LIMITED'):
        _takeBack(first, added);
        await _sleep(_retryAfter);
      case _Refused(code: 'NOT_ALLOWED'):
        _takeBack(first, added);
        _dropAll(offered, PublishFailure.notAllowed);
      case _Refused(:final code):
        _abandon(added); // the media server may hold part of this offer, so the connection goes
        _dropAll(offered, _failureOf(code));
      case _Timeout():
        _abandon(added);
        _dropAll(offered, PublishFailure.noAnswer);
      case _Lost():
        _abandon(added); // the answer will not come: publish again on a new connection
    }
  }

  Future<void> _confirm(
      int epoch, RTCPeerConnection pc, List<_Slot> added, List<String> mids, _Published r) async {
    final tracks = r.message['tracks'];
    if (tracks is List) {
      for (final track in tracks) {
        if (track is! Map || track['trackId'] is! String) continue;
        for (final (index, slot) in added.indexed) {
          if (track['mid'] == mids[index]) slot.trackId = track['trackId'] as String;
        }
      }
    }
    final offered = [for (final slot in added) slot.kind];
    try {
      final sdp = r.message['sdp'];
      await pc.setRemoteDescription(RTCSessionDescription(sdp is String ? sdp : '', 'answer'));
    } catch (_) {
      r.done();
      if (!_live(epoch)) return;
      _abandon(added);
      _dropAll(offered, PublishFailure.negotiationFailed);
      return;
    }
    r.done();
    if (!_live(epoch)) return;
    for (final slot in added) {
      final kind = slot.kind;
      if (!identical(_slots[kind], slot)) continue;
      if (slot.trackId == null) {
        final source = _emptySlot(kind);
        _drop(kind, PublishFailure.mediaUnavailable);
        if (source != null) _release(source);
        continue;
      }
      slot.roomMuted = false; // the room takes a new track as unmuted
      final want = _wanted[kind];
      if (want != null && identical(slot.source, want)) _settle(want, null);
    }
    _watchLowLayer();
    _syncMuted();
  }

  /// These sections may exist on the media server: they go with their connection, which is replaced.
  void _abandon(List<_Slot> slots) {
    for (final slot in slots) {
      if (!identical(_slots[slot.kind], slot)) continue;
      final source = _emptySlot(slot.kind);
      if (source != null) _release(source);
    }
    _replaceWanted = true;
  }

  /// ICE restart: a new offer that keeps the sections, answered with `published`.
  Future<void> _restart(int epoch) async {
    final pc = _pc;
    final forced = _restartForced;
    _restartForced = false;
    if (pc == null) return;
    if (!forced &&
        _state != RTCPeerConnectionState.RTCPeerConnectionStateFailed &&
        _state != RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
      return;
    }
    if (!_slots.values.any((slot) => slot.trackId != null)) {
      _replaceWanted = true; // the room refuses a restart with nothing published
      return;
    }
    await _pace(_Paced.restart);
    if (!_live(epoch) || !identical(_pc, pc)) return;
    final String sdp;
    try {
      final offer = await pc.createOffer(_restartConstraints);
      if (!_live(epoch) || !identical(_pc, pc)) return;
      await pc.setLocalDescription(RTCSessionDescription(withDtx(offer.sdp ?? ''), 'offer'));
      sdp = (await pc.getLocalDescription())?.sdp ?? '';
    } catch (_) {
      if (_live(epoch)) _replaceWanted = true;
      return;
    }
    if (!_live(epoch) || !identical(_pc, pc)) return;
    final reqId = _nextReqId();
    final reply = _expect(reqId);
    if (!_send({'t': 'restart', 'reqId': reqId, 'sdp': sdp})) {
      _answer(reqId, const _Lost());
      _restartWanted = true;
      _restartForced = forced;
      _stalled = true;
      return;
    }
    _noteSent(_Paced.restart);
    _restartReq = reqId;
    final r = await reply;
    if (_restartReq == reqId) _restartReq = null;
    if (!_live(epoch) || !identical(_pc, pc)) {
      if (r is _Published) r.done();
      return;
    }
    if (r is! _Published) {
      _replaceWanted = true;
      return;
    }
    try {
      final answer = r.message['sdp'];
      await pc.setRemoteDescription(RTCSessionDescription(answer is String ? answer : '', 'answer'));
    } catch (_) {
      _replaceWanted = true;
    }
    r.done();
  }
}

PublishFailure _failureOf(String code) => switch (code) {
      'INVALID_MESSAGE' => PublishFailure.invalidMessage,
      'NOT_ALLOWED' => PublishFailure.notAllowed,
      'TRACK_NOT_FOUND' => PublishFailure.trackNotFound,
      'RATE_LIMITED' => PublishFailure.rateLimited,
      'SCREEN_BUSY' => PublishFailure.screenBusy,
      _ => PublishFailure.mediaUnavailable,
    };

/// One section of the connection.
class _Slot {
  _Slot(this.kind, this.transceiver, this.source);

  final MediaKind kind;
  final RTCRtpTransceiver transceiver;

  /// What the sender carries: null while it is off.
  MediaSource? source;

  /// The room's id, once published.
  String? trackId;

  /// What the room believes about it; null when it must be told again.
  bool? roomMuted;
  bool mutedForced = false;

  /// What watches its low layer, for a camera.
  LowLayerWatch? low;
}

sealed class _Reply {
  const _Reply();
}

class _Published extends _Reply {
  const _Published(this.message, this.done);

  final Map<String, dynamic> message;

  /// Tells whoever delivered it that it has been applied.
  final void Function() done;
}

class _Refused extends _Reply {
  const _Refused(this.code);

  final String code;
}

class _Lost extends _Reply {
  const _Lost();
}

class _Timeout extends _Reply {
  const _Timeout();
}
