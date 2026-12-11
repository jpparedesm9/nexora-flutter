// Who is big on a phone screen and who is small. Pure.
//
// The big place follows the voice, but slowly (the web client's follow.ts): a voice has to be steady for
// [followStable] before it counts, and whoever is there stays at least [followHold]. Every change is a change of video
// layers, which the SFU bills and the eye notices, so a cough must not cause one.
import 'dart:math';

import 'state.dart';

const followStable = Duration(seconds: 1);
const followHold = Duration(seconds: 4);

final class Follow {
  const Follow({this.current, this.since, this.candidate, this.candidateSince, this.checkAt});

  /// Nobody to follow yet.
  static const none = Follow();

  /// Who is followed, and since when.
  final String? current;
  final DateTime? since;

  /// A voice that would take the place if it stays steady.
  final String? candidate;
  final DateTime? candidateSince;

  /// When to look again even if nothing changes; null: nothing to wait for.
  final DateTime? checkAt;
}

/// The next state. [speakers] is who speaks now, in the room's order; [eligible] is who may be followed (everyone but
/// oneself). Whoever is followed stays while they speak and while nobody else does.
Follow followSpeaker(Follow previous, List<String> speakers, List<String> eligible, DateTime now) {
  final may = eligible.toSet();
  final voices = speakers.where(may.contains).toList();
  final current = may.contains(previous.current) ? previous.current : null;
  if (current == null) return voices.isEmpty ? Follow.none : Follow(current: voices.first, since: now);

  final since = previous.since ?? now;
  if (voices.isEmpty || voices.contains(current)) return Follow(current: current, since: since);

  // The same candidate keeps its start while it keeps speaking, whatever the order of the voices.
  final kept = voices.contains(previous.candidate);
  final candidate = kept ? previous.candidate! : voices.first;
  final candidateSince = kept ? previous.candidateSince! : now;
  final steady = candidateSince.add(followStable);
  final held = since.add(followHold);
  final readyAt = steady.isAfter(held) ? steady : held;
  if (!now.isBefore(readyAt)) return Follow(current: candidate, since: now);
  return Follow(
    current: current,
    since: since,
    candidate: candidate,
    candidateSince: candidateSince,
    checkAt: readyAt,
  );
}

/// One box on screen.
typedef StageTile = ({String participantId, MediaKind kind});

/// How many small boxes there are.
const _stripSize = 3;

final class Stage {
  const Stage({this.main, this.strip = const [], this.self = false, this.more = 0});

  /// The big box; null when there is nobody else.
  final StageTile? main;

  /// Whose cameras are small, by participant id.
  final List<String> strip;

  /// One's own camera is on: it is the last small box, after [strip].
  final bool self;

  /// How many people are in neither.
  final int more;
}

/// A shared screen is big; without one, [followed]; without that, a host, else whoever came first. The small boxes are
/// hosts, then who was given the floor, then the rest in join order. Oneself is never big, and is the last small box
/// while one's own camera is on, in the place of the third of the others.
Stage stageOf(MeetingState state, {String? followed}) {
  final selfId = state.self?.participantId;
  final others = [
    for (final person in state.participants)
      if (person.participantId != selfId) person,
  ];
  final present = {for (final person in others) person.participantId};
  bool granted(Participant person) => state.grants?[person.participantId]?.isNotEmpty ?? false;
  final ordered = [
    ...others.where((p) => p.role == Role.host),
    ...others.where((p) => p.role != Role.host && granted(p)),
    ...others.where((p) => p.role != Role.host && !granted(p)),
  ];

  final sharer = state.tracks
      .where((t) => t.kind == TrackKind.screen && !t.muted && present.contains(t.participantId))
      .firstOrNull
      ?.participantId;
  final big = present.contains(followed)
      ? followed
      : (others.where((p) => p.role == Role.host).firstOrNull ?? others.firstOrNull)?.participantId;
  final StageTile? main = sharer != null
      ? (participantId: sharer, kind: MediaKind.screen)
      : big != null
          ? (participantId: big, kind: MediaKind.camera)
          : null;

  final rest = [
    for (final person in ordered)
      if (main == null || main.kind != MediaKind.camera || main.participantId != person.participantId)
        person.participantId,
  ];
  final self = selfId != null && state.local.camera;
  final room = self ? _stripSize - 1 : _stripSize;
  return Stage(
    main: main,
    strip: List.unmodifiable(rest.take(room)),
    self: self,
    more: max(0, rest.length - room),
  );
}
