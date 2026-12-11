// The receiving side: one peer connection on which the room offers (the Nexora protocol, "Recibir";
// the web client's receiver.ts).
//
// Offers are applied one at a time, in order. `newSession` (or a dead connection) replaces the connection first. Each
// offer names only the tracks it adds, so `mid -> trackId` accumulates for as long as the connection lives; the track of
// a mid is read from its transceiver after the answer, which also covers a mid the SFU uses again. Audio that arrives
// plays by itself; video is handed over with `onTrack` to whoever draws it. A removed track (`remove`) is never handed
// over again: `trackRemoved` may arrive before an offer that still names it. What `onTrack` throws is swallowed, so that
// a listener cannot cost another track or an answer.
//
// The answer of the last offer is kept: the room sends a pending offer again after a reconnection, with the same
// `offerId`, and gets the same answer without the SDP being applied twice. An answer that cannot be sent is not retried
// otherwise.
//
// Every answer carries its own `reqId`; the room's error for one of them (`refused`) breaks the connection it was sent
// on (the room may have given up its session).
//
// A connection that fails, or on which a negotiation fails, is reported once with `onBroken`; the client then sends
// `reset{receive}`, calls `reset()` and asks for its view again. Nothing here logs.
import 'dart:async';

import 'package:webrtc_interface/webrtc_interface.dart';

import 'ports.dart';

class Receiver {
  Receiver({
    required this._send,
    required this._iceServers,
    required this._createPeerConnection,
    required this._onTrack,
    required this._onBroken,
  });

  /// False when the socket is down: the answer is lost.
  final bool Function(Map<String, dynamic> message) _send;

  /// Read each time a connection is created (TURN credentials expire).
  final List<Object?> Function() _iceServers;
  final CreatePeerConnection _createPeerConnection;

  /// A track of the room started arriving, or changed; null: it is gone.
  final void Function(String trackId, RemoteVideo? video) _onTrack;

  /// The connection is of no use any more. Called once per connection.
  final void Function() _onBroken;

  _Link? _link;
  _Link? _kept; // replaced by `renew`, and not closed yet
  int _epoch = 0; // grows with `reset` and `renew`: offers received before are not applied
  int _answerCount = 0;
  bool _closed = false;
  Future<void> _queue = Future.value();

  /// One set per offer not yet finished: the track ids forgotten since it arrived.
  final _unfinished = <Set<String>>{};

  /// Removed track ids, kept for good: the room never uses a track id again.
  final _removed = <String>{};

  /// Whether there is a connection that can still be used. False before the first offer.
  bool get alive => !(_link?.dead ?? true);

  /// Completes once the offer was answered or given up; never throws.
  Future<void> onOffer(Map<String, dynamic> offer) {
    if (_closed) return Future.value();
    final epoch = _epoch;
    final forgotten = <String>{};
    _unfinished.add(forgotten);
    // `send` or `onBroken` may throw: the next offer is still applied.
    return _queue = _queue
        .then((_) => _apply(offer, epoch, forgotten))
        .catchError((Object _) {})
        .whenComplete(() => _unfinished.remove(forgotten));
  }

  /// Tracks no longer received but still published (dropped from the view): a later offer hands them over again.
  void forget(Iterable<String> trackIds) {
    final ids = trackIds.toSet();
    for (final forgotten in _unfinished) {
      forgotten.addAll(ids);
    }
    final link = _link;
    if (link == null) return;
    final mids = [
      for (final MapEntry(:key, :value) in link.tracks.entries)
        if (ids.contains(value.trackId)) key,
    ];
    for (final mid in mids) {
      final gone = link.tracks.remove(mid);
      if (gone != null) _tell(gone.trackId, null);
      if (!identical(_link, link)) return; // the listener reset: the rest have been told
    }
  }

  /// Tracks that no longer exist (the room's `trackRemoved`): never handed over again.
  void remove(Iterable<String> trackIds) {
    final ids = trackIds.toList();
    _removed.addAll(ids);
    forget(ids);
  }

  /// The room refused the answer sent with [reqId]: its connection, if still the current one, is broken.
  void refused(String reqId) {
    final link = _link;
    if (link != null && link.answers.contains(reqId)) _broke(link);
  }

  /// Drops the connection and the offers not yet answered. Sends nothing.
  void reset() {
    _epoch++;
    _drop();
    _closeKept();
  }

  /// `reset` for a connection that did not break (the phone changed networks): it is left open until the room offers on
  /// a new one. Before offering, the room closes on the SFU what the old one carries, and the SFU answers that at once
  /// only while it has not heard that the connection closed: after that it takes some five seconds, all of them silent.
  void renew() {
    _epoch++;
    final old = _detach();
    if (old == null) return; // one kept from an earlier change is still the one to close
    _closeKept();
    _kept = old;
    _takeAway(old);
  }

  /// `reset` for good: later offers are ignored.
  void close() {
    _closed = true;
    reset();
  }

  Future<void> _apply(Map<String, dynamic> offer, int epoch, Set<String> forgotten) async {
    final offerId = offer['offerId'];
    final sdp = offer['sdp'];
    if (offerId is! String || sdp is! String) return;
    final current = _link;
    if (current != null && !current.dead && current.answered?.offerId == offerId) return _sendAnswer(current);
    if (current != null && (offer['newSession'] == true || current.dead)) _drop();
    if (epoch != _epoch) return; // reset before its turn
    _closeKept(); // the room offers again, so it is done with the old connection
    final link = _link ?? await _open(epoch);
    if (link == null) return;
    // A closed connection may never settle what it was asked: dropping it lets the queue go on.
    await Future.any([_negotiate(link, offerId, sdp, offer['tracks'], forgotten), link.dropped.future]);
  }

  /// Null if the connection could not be created, or was no longer wanted by the time it was.
  Future<_Link?> _open(int epoch) async {
    final RTCPeerConnection pc;
    try {
      pc = await _createPeerConnection({
        'iceServers': _iceServers(),
        'bundlePolicy': 'max-bundle',
        'sdpSemantics': 'unified-plan',
      });
    } catch (_) {
      if (epoch == _epoch) _onBroken();
      return null;
    }
    if (epoch != _epoch) {
      _discard(pc);
      return null;
    }
    final link = _Link(pc);
    pc.onConnectionState = (state) {
      link.state = state;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) _broke(link);
    };
    pc.onTrack = (event) => _onStream(link, event);
    return _link = link;
  }

  /// A phone draws a track by its stream, which only this event carries. It may come after the track was handed over.
  void _onStream(_Link link, RTCTrackEvent event) {
    final id = event.track.id;
    final stream = event.streams.firstOrNull;
    if (!identical(_link, link) || id == null || stream == null) return;
    link.streams[id] = stream;
    for (final MapEntry(:key, :value) in link.tracks.entries.toList()) {
      if (value.video.track.id != id || value.video.stream?.id == stream.id) continue;
      final video = RemoteVideo(value.video.track, stream);
      link.tracks[key] = (trackId: value.trackId, video: video);
      _tell(value.trackId, video);
    }
  }

  Future<void> _negotiate(_Link link, String offerId, String offer, Object? added, Set<String> forgotten) async {
    // False once the connection was dropped or broke: nothing of it is answered or handed over.
    bool usable() => identical(_link, link) && !link.broken;
    final String sdp;
    try {
      await link.pc.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
      if (!usable()) return;
      final answer = await link.pc.createAnswer();
      if (!usable()) return;
      await link.pc.setLocalDescription(answer);
      if (!usable()) return;
      sdp = (await link.pc.getLocalDescription())?.sdp ?? answer.sdp ?? '';
      if (!usable()) return;
    } catch (_) {
      _broke(link);
      return;
    }
    link.answered = (offerId: offerId, sdp: sdp);
    _sendAnswer(link);
    await _deliver(link, added, forgotten);
  }

  /// Hands over the tracks an offer added. A listener may reset at any call.
  Future<void> _deliver(_Link link, Object? added, Set<String> forgotten) async {
    if (added is! List || added.isEmpty) return;
    final List<RTCRtpTransceiver> transceivers;
    try {
      transceivers = await link.pc.getTransceivers();
    } catch (_) {
      _broke(link);
      return;
    }
    final byMid = {for (final transceiver in transceivers) transceiver.mid: transceiver.receiver.track};
    for (final entry in added) {
      if (!identical(_link, link) || link.broken) return;
      if (entry case {'mid': final String mid, 'trackId': final String trackId}) {
        final before = link.tracks[mid];
        if (before != null && before.trackId != trackId) {
          link.tracks.remove(mid);
          _tell(before.trackId, null);
          if (!identical(_link, link)) return;
        }
        final track = byMid[mid];
        if (track == null || before?.trackId == trackId) continue;
        if (forgotten.contains(trackId) || _removed.contains(trackId)) continue;
        // The same track pulled again comes on another mid: the old one no longer speaks for it.
        link.tracks.removeWhere((_, other) => other.trackId == trackId);
        final video = RemoteVideo(track, link.streams[track.id]);
        link.tracks[mid] = (trackId: trackId, video: video);
        _tell(trackId, video);
      }
    }
  }

  void _tell(String trackId, RemoteVideo? video) {
    try {
      _onTrack(trackId, video);
    } catch (_) {
      // the listener's fault: the other tracks and the answer still go
    }
  }

  /// Takes back everything a connection that is out of use had handed over.
  void _takeAway(_Link link) {
    final tracks = [...link.tracks.values];
    link.tracks.clear();
    for (final track in tracks) {
      _tell(track.trackId, null);
    }
  }

  void _sendAnswer(_Link link) {
    final answered = link.answered!;
    final reqId = 'ans-${++_answerCount}';
    link.answers.add(reqId);
    _send({'t': 'answer', 'reqId': reqId, 'offerId': answered.offerId, 'sdp': answered.sdp});
  }

  void _broke(_Link link) {
    if (!identical(_link, link) || link.broken) return;
    link.broken = true;
    _onBroken();
  }

  void _drop() {
    final old = _detach();
    if (old == null) return;
    _discard(old.pc);
    _takeAway(old);
  }

  /// Takes the current connection out of use without closing it. Null if there is none.
  _Link? _detach() {
    final old = _link;
    if (old == null) return null;
    _link = null;
    old.pc.onConnectionState = null;
    old.pc.onTrack = null;
    old.dropped.complete();
    return old;
  }

  void _closeKept() {
    final kept = _kept;
    _kept = null;
    if (kept != null) _discard(kept.pc);
  }

  /// Closes a connection and frees what the phone holds for it.
  void _discard(RTCPeerConnection pc) {
    unawaited(Future.sync(() async {
      await pc.close();
      await pc.dispose();
    }).catchError((Object _) {})); // already closed
  }
}

class _Link {
  _Link(this.pc);

  final RTCPeerConnection pc;
  final dropped = Completer<void>();

  /// The reqIds of the answers sent on this connection.
  final answers = <String>{};

  /// What this connection has handed over, by mid.
  final tracks = <String, ({String trackId, RemoteVideo video})>{};

  /// The stream of each of the phone's tracks, by its id.
  final streams = <String, MediaStream>{};
  ({String offerId, String sdp})? answered;
  RTCPeerConnectionState? state;
  bool broken = false;

  bool get dead =>
      broken ||
      state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
      state == RTCPeerConnectionState.RTCPeerConnectionStateClosed;
}
