// Pure reducer of what the room says (the web client's store.ts). It never changes its input and returns the same
// object when nothing changes. `local`, `errorCode` and `mediaError` belong to the client and are never touched here.
// A message this client cannot read (a newer room, say) changes nothing.
import 'state.dart';

const _maxChatEntries = 200;

MeetingState reduce(MeetingState state, Map<String, dynamic> message) {
  try {
    return _apply(state, message);
  } on FormatException {
    return state;
  }
}

/// Whether [participantId] (oneself by default) may send [kind]: a host anything; anyone else what the meeting allows
/// everybody or a host granted them. What the room enforces; the interface only shows it.
bool mayUse(MeetingState state, MediaKind kind, [String? participantId]) {
  final id = participantId ?? state.self?.participantId;
  final who = state.self?.participantId == id
      ? state.self
      : state.participants.where((p) => p.participantId == id).firstOrNull;
  if (who?.role == Role.host) return true;
  final permissions = state.permissions;
  final everybody = switch (kind) {
    MediaKind.audio => permissions.canUnmute,
    MediaKind.camera => permissions.canVideo,
    MediaKind.screen => permissions.canShareScreen,
  };
  return everybody || (id != null && (state.grants?[id]?.contains(kind) ?? false));
}

MeetingState _apply(MeetingState state, Map<String, dynamic> message) {
  switch (message['t']) {
    case 'welcome':
      return _welcome(state, message);
    case 'joined':
    case 'updated':
      final participant = _participant(message['participant']);
      final index = state.participants.indexWhere((p) => p.participantId == participant.participantId);
      if (index < 0) {
        if (message['t'] != 'joined') return state;
        return state.copyWith(participants: List.unmodifiable([...state.participants, participant]));
      }
      if (state.participants[index] == participant) return state;
      return state.copyWith(participants: List.unmodifiable([...state.participants]..[index] = participant));
    case 'left':
      final id = _read<String>(message, 'participantId');
      if (!state.participants.any((p) => p.participantId == id)) return state;
      return state.copyWith(
        participants: List.unmodifiable(state.participants.where((p) => p.participantId != id)),
        tracks: List.unmodifiable(state.tracks.where((t) => t.participantId != id)),
        hands: List.unmodifiable(state.hands.where((other) => other != id)),
        speakers: List.unmodifiable(state.speakers.where((other) => other != id)),
        grants: () => _withGrant(state.grants, id, const []),
      );
    case 'granted':
      final id = _read<String>(message, 'participantId');
      final kinds = _kinds(message['kinds']);
      final held = state.grants?[id] ?? const <MediaKind>[];
      if (state.grants != null && _same(held, kinds)) return state;
      return state.copyWith(grants: () => _withGrant(state.grants ?? const {}, id, kinds));
    case 'trackAdded':
      final track = _track(message['track']);
      final index = state.tracks.indexWhere((t) => t.trackId == track.trackId);
      if (index < 0) return state.copyWith(tracks: List.unmodifiable([...state.tracks, track]));
      if (state.tracks[index] == track) return state;
      return state.copyWith(tracks: List.unmodifiable([...state.tracks]..[index] = track));
    case 'trackRemoved':
      final id = _read<String>(message, 'trackId');
      if (!state.tracks.any((t) => t.trackId == id)) return state;
      return state.copyWith(tracks: List.unmodifiable(state.tracks.where((t) => t.trackId != id)));
    case 'trackMuted':
      final id = _read<String>(message, 'trackId');
      final muted = _read<bool>(message, 'muted');
      final index = state.tracks.indexWhere((t) => t.trackId == id);
      if (index < 0 || state.tracks[index].muted == muted) return state;
      final old = state.tracks[index];
      final changed = Track(trackId: old.trackId, participantId: old.participantId, kind: old.kind, muted: muted);
      return state.copyWith(tracks: List.unmodifiable([...state.tracks]..[index] = changed));
    case 'speakers':
      final ids = _strings(message['participantIds']);
      return _same(ids, state.speakers) ? state : state.copyWith(speakers: ids);
    case 'hand':
      final id = _read<String>(message, 'participantId');
      final raised = _read<bool>(message, 'raised');
      if (state.hands.contains(id) == raised) return state;
      return state.copyWith(
        hands: List.unmodifiable(raised ? [...state.hands, id] : state.hands.where((other) => other != id)),
      );
    case 'chat':
      final entry = ChatEntry(
        participantId: _read(message, 'participantId'),
        name: _read(message, 'name'),
        text: _read(message, 'text'),
        at: _read(message, 'at'),
      );
      final chat = [...state.chat, entry];
      return state.copyWith(
        chat: List.unmodifiable(chat.skip(chat.length > _maxChatEntries ? chat.length - _maxChatEntries : 0)),
      );
    case 'recordingState':
      final recording = Recording.values.asNameMap()[message['state']];
      if (recording == null || recording == state.recording) return state;
      return state.copyWith(recording: recording);
    case 'warning':
      final closesAt = _read<String>(message, 'closesAt');
      return state.suspensionClosesAt == closesAt ? state : state.copyWith(suspensionClosesAt: () => closesAt);
    case 'warningCleared':
      return state.suspensionClosesAt == null ? state : state.copyWith(suspensionClosesAt: () => null);
    case 'closed':
      // A reason this client does not know is still the end.
      final reason = LeftReason.values.asNameMap()[_read<String>(message, 'reason')] ?? LeftReason.error;
      if (state.phase == Phase.left && state.leftReason == reason) return state;
      return state.copyWith(phase: Phase.left, leftReason: () => reason);
    default:
      // Messages for the media side of the client, and those of a newer room.
      return state;
  }
}

/// The welcome is read as far as it goes: a part this client cannot read counts as absent, an entry as not there.
/// Only a welcome that does not say who we are is of no use at all.
MeetingState _welcome(MeetingState state, Map<String, dynamic> message) {
  final self = _self(message['self']);
  final meeting = _map(message['meeting']);
  final permissions = _map(meeting['permissions']);
  final usual = MeetingState.initial.permissions;
  bool may(String key, bool otherwise) => switch (permissions[key]) {
        final bool value => value,
        _ => otherwise,
      };
  final title = meeting['title'];
  final pageSize = meeting['pageSize'];
  final others = _readable(message['participants'], _participant);
  final tracks = _readable(message['tracks'], _track);
  final hands = _readable(message['hands'], _string);
  final grants = message['grants'] is List
      ? <String, List<MediaKind>>{
          for (final (id, kinds) in _readable(message['grants'], _grant)) id: kinds,
        }
      : null;
  // Absent: a meeting without recording, and a welcome is the whole truth again.
  final recording = message['recording'] == null
      ? Recording.off
      : Recording.values.asNameMap()[message['recording']] ?? state.recording;

  return state.copyWith(
    phase: Phase.joined,
    leftReason: () => null,
    self: () => self,
    title: () => title is String ? title : null,
    permissions: Permissions(
      canUnmute: may('canUnmute', usual.canUnmute),
      canVideo: may('canVideo', usual.canVideo),
      canShareScreen: may('canShareScreen', usual.canShareScreen),
      canChat: may('canChat', usual.canChat),
    ),
    grants: () => grants == null ? null : Map.unmodifiable(grants),
    recording: recording,
    pageSize: pageSize is int && pageSize > 0 ? pageSize : MeetingState.initial.pageSize,
    media: () => mediaPolicyFrom(meeting['media']),
    participants: _withSelf(message['resumed'] == true ? state.participants : const [], others, self),
    tracks: tracks,
    hands: hands,
    // The welcome carries neither: both arrive again if still true.
    speakers: const [],
    suspensionClosesAt: () => null,
  );
}

/// The welcome lists the others in join order, without self. A resumed participant goes back to their place among the
/// ones already known; anyone else is the newest and goes last.
List<Participant> _withSelf(List<Participant> known, List<Participant> others, Participant self) {
  final at = known.indexWhere((p) => p.participantId == self.participantId);
  if (at < 0) return List.unmodifiable([...others, self]);
  final before = {for (final p in known.take(at)) p.participantId};
  final index = others.where((p) => before.contains(p.participantId)).length;
  return List.unmodifiable([...others.take(index), self, ...others.skip(index)]);
}

/// [grants] with [id] holding [kinds] (none: no entry). Null stays null: a room without grants.
Map<String, List<MediaKind>>? _withGrant(Map<String, List<MediaKind>>? grants, String id, List<MediaKind> kinds) {
  if (grants == null) return null;
  return Map.unmodifiable({
    for (final entry in grants.entries)
      if (entry.key != id) entry.key: entry.value,
    if (kinds.isNotEmpty) id: kinds,
  });
}

T _read<T>(Object? json, String key) {
  if (json is Map) {
    final value = json[key];
    if (value is T) return value;
  }
  throw const FormatException('unreadable message');
}

List<String> _strings(Object? json) {
  if (json is List && json.every((item) => item is String)) return List.unmodifiable(json.cast<String>());
  throw const FormatException('unreadable message');
}

String _string(Object? json) => json is String ? json : throw const FormatException('unreadable message');

Map<Object?, Object?> _map(Object? json) => json is Map ? json : const {};

/// The entries of [json] that can be read; none if it is not a list.
List<T> _readable<T>(Object? json, T Function(Object? entry) read) {
  final entries = <T>[];
  if (json is List) {
    for (final entry in json) {
      try {
        entries.add(read(entry));
      } on FormatException {
        // that one is left out
      }
    }
  }
  return List.unmodifiable(entries);
}

(String, List<MediaKind>) _grant(Object? json) =>
    (_read(json, 'participantId'), _kinds(_read<List<Object?>>(json, 'kinds')));

/// Oneself needs no more than an id to be in the meeting.
Participant _self(Object? json) {
  final id = _read<String>(json, 'participantId');
  final given = _map(json);
  final name = given['name'];
  return _participant({...given, 'participantId': id, 'name': name is String ? name : ''});
}

/// Kinds this client does not know are left out.
List<MediaKind> _kinds(Object? json) =>
    List.unmodifiable([for (final name in _strings(json)) ?MediaKind.values.asNameMap()[name]]);

Participant _participant(Object? json) {
  final picture = json is Map ? json['picture'] : null;
  return Participant(
    participantId: _read(json, 'participantId'),
    name: _read(json, 'name'),
    role: json is Map && json['role'] == 'host' ? Role.host : Role.participant,
    picture: picture is String ? picture : null,
  );
}

Track _track(Object? json) => Track(
      trackId: _read(json, 'trackId'),
      participantId: _read(json, 'participantId'),
      kind: TrackKind.values.asNameMap()[_read<String>(json, 'kind')] ?? TrackKind.unknown,
      muted: _read(json, 'muted'),
    );

bool _same<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
