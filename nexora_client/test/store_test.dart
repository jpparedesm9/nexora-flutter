// Port of the web client's store.test.ts.
import 'package:nexora_client/src/state.dart';
import 'package:nexora_client/src/store.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const me = 1;
const ana = 2;
const bo = 3;

final meJson = participantJson(me);
final anaJson = participantJson(ana, role: 'host');
final boJson = participantJson(bo);

MeetingState apply(MeetingState state, List<Map<String, dynamic>> messages) => messages.fold(state, reduce);

MeetingState joined([List<Map<String, dynamic>> messages = const []]) =>
    apply(MeetingState.initial, [welcomeMessage(others: [anaJson]), ...messages]);

List<String> ids(MeetingState state) => [for (final p in state.participants) p.participantId];

Map<String, dynamic> trackAdded(Map<String, dynamic> track) => {'t': 'trackAdded', 'track': track};
Map<String, dynamic> speakers(List<String> who) => {'t': 'speakers', 'participantIds': who};
Map<String, dynamic> hand(int who, bool raised) => {'t': 'hand', 'participantId': ptc(who), 'raised': raised};
Map<String, dynamic> chatLine(String text) =>
    {'t': 'chat', 'participantId': ptc(ana), 'name': 'Person 2', 'text': text, 'at': '2026-12-04T10:00:00Z'};
const warning = {'t': 'warning', 'code': 'SUSPENDED', 'closesAt': '2026-12-04T10:05:00Z'};

void main() {
  group('room state', () {
    test('starts idle and empty', () {
      const state = MeetingState.initial;
      expect(state.phase, Phase.idle);
      expect(state.leftReason, isNull);
      expect(state.errorCode, isNull);
      expect(state.self, isNull);
      expect(state.title, isNull);
      expect(state.permissions,
          const Permissions(canUnmute: true, canVideo: true, canShareScreen: false, canChat: true));
      expect(state.grants, isNull);
      expect(state.recording, Recording.off);
      expect(state.participants, isEmpty);
      expect(state.tracks, isEmpty);
      expect(state.hands, isEmpty);
      expect(state.speakers, isEmpty);
      expect(state.chat, isEmpty);
      expect(state.suspensionClosesAt, isNull);
      expect(state.local, const LocalMedia());
      expect(state.mediaError, isNull);
    });

    test('keeps recording off unless the welcome says otherwise, and follows recordingState', () {
      expect(joined().recording, Recording.off);
      expect(reduce(MeetingState.initial, welcomeMessage(recording: 'interrupted')).recording, Recording.interrupted);
      final starting = reduce(MeetingState.initial, welcomeMessage(recording: 'starting'));
      expect(starting.recording, Recording.starting);
      final on = reduce(starting, {'t': 'recordingState', 'state': 'on'});
      expect(on.recording, Recording.on);
      expect(reduce(on, {'t': 'recordingState', 'state': 'interrupted'}).recording, Recording.interrupted);
      expect(reduce(on, {'t': 'recordingState', 'state': 'on'}), same(on));
      // A welcome is the whole truth again: one without `recording` is a meeting without one.
      expect(reduce(on, welcomeMessage(resumed: true)).recording, Recording.off);
    });

    test('reads the page size and the media policy of the welcome', () {
      const standard = {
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
      MeetingState of(Map<String, Object?> meeting) => reduce(MeetingState.initial, welcomeMessage(meeting: meeting));
      expect(MeetingState.initial.pageSize, 9);
      expect(MeetingState.initial.media, isNull);

      final state = of({'media': standard});
      expect(state.pageSize, 4);
      expect(state.media?.videoBudgetKbps, 1000);
      expect(state.media?.maxCameras, 6);
      expect(state.media?.raise, MediaRaise.group);
      expect(state.media?.maxFps, 24);
      expect(state.media?.layers[Rid.a]?.kbps, 800);
      expect(state.media?.layers[Rid.c]?.scale, 4);

      expect(of({}).media, isNull);
      expect(of({'media': 'x'}).media, isNull);
      expect(of({'media': {...standard, 'camera': {}}}).media, isNull);
      expect(of({'pageSize': 'many'}).pageSize, 9);
      expect(of({'pageSize': 0}).pageSize, 9);
      // A welcome is the whole truth again.
      expect(reduce(state, welcomeMessage(resumed: true)).media, isNull);
    });

    test('fills participants, tracks, hands and meeting from welcome', () {
      final state = reduce(MeetingState.initial,
          welcomeMessage(others: [anaJson, boJson], tracks: [trackJson('t1', ana)], hands: [ptc(bo)]));
      expect(state.phase, Phase.joined);
      expect(state.self?.participantId, ptc(me));
      expect(state.title, 'Class');
      expect(state.permissions,
          const Permissions(canUnmute: true, canVideo: false, canShareScreen: true, canChat: false));
      expect(state.tracks, [Track(trackId: 't1', participantId: ptc(ana), kind: TrackKind.audio, muted: false)]);
      expect(state.hands, [ptc(bo)]);
      // Join order: the newcomer is the last one.
      expect(ids(state), [ptc(ana), ptc(bo), ptc(me)]);
    });

    test('adds, updates and removes participants, with their tracks and hand', () {
      final added = reduce(joined(), {'t': 'joined', 'participant': boJson});
      expect(ids(added), [ptc(ana), ptc(me), ptc(bo)]);

      final updated = reduce(added, {'t': 'updated', 'participant': {...anaJson, 'name': 'Ana María'}});
      expect(updated.participants.first.name, 'Ana María');
      expect(added.participants.first.name, 'Person 2', reason: 'the input is left alone');

      final busy = apply(updated, [
        trackAdded(trackJson('t1', bo)),
        trackAdded(trackJson('t2', bo, kind: 'camera')),
        trackAdded(trackJson('t3', ana)),
        hand(bo, true),
        hand(ana, true),
        speakers([ptc(bo)]),
      ]);
      final gone = reduce(busy, {'t': 'left', 'participantId': ptc(bo)});
      expect(ids(gone), [ptc(ana), ptc(me)]);
      expect([for (final t in gone.tracks) t.trackId], ['t3']);
      expect(gone.hands, [ptc(ana)]);
      expect(gone.speakers, isEmpty);

      final lowered = reduce(gone, hand(ana, false));
      expect(lowered.hands, isEmpty);
      expect(reduce(lowered, {'t': 'trackRemoved', 'trackId': 't3'}).tracks, isEmpty);
    });

    test('tracks mute state and speakers', () {
      final start = joined([trackAdded(trackJson('t1', ana))]);
      final muted = reduce(start, {'t': 'trackMuted', 'trackId': 't1', 'muted': true});
      expect(muted.tracks.single.muted, isTrue);
      expect(start.tracks.single.muted, isFalse);
      expect(reduce(muted, {'t': 'trackMuted', 'trackId': 't1', 'muted': false}).tracks.single.muted, isFalse);

      final speaking = reduce(muted, speakers([ptc(ana)]));
      expect(speaking.speakers, [ptc(ana)]);
      expect(reduce(speaking, speakers([])).speakers, isEmpty);
    });

    test('keeps only the last 200 chat entries', () {
      final state = apply(joined(), [for (var n = 0; n < 205; n++) chatLine('message $n')]);
      expect(state.chat, hasLength(200));
      expect(state.chat.first,
          ChatEntry(participantId: ptc(ana), name: 'Person 2', text: 'message 5', at: '2026-12-04T10:00:00Z'));
      expect(state.chat.last.text, 'message 204');
    });

    test('sets and clears the suspension warning', () {
      final warned = reduce(joined(), warning);
      expect(warned.suspensionClosesAt, '2026-12-04T10:05:00Z');
      expect(reduce(warned, {'t': 'warningCleared'}).suspensionClosesAt, isNull);
    });

    test('welcome after a reconnect resets speakers and warning', () {
      final before = joined([
        {'t': 'joined', 'participant': boJson},
        speakers([ptc(ana)]),
        warning,
        chatLine('hi'),
      ]).copyWith(
        phase: Phase.reconnecting,
        errorCode: () => ErrorCode.deviceDenied,
        local: const LocalMedia(audio: true),
      );
      final after = reduce(before, welcomeMessage(others: [anaJson, boJson], resumed: true));
      expect(after.phase, Phase.joined);
      expect(after.speakers, isEmpty);
      expect(after.suspensionClosesAt, isNull);
      // What the welcome does not bring stays: chat since this client joined, local sources and the device notice.
      expect(after.chat, before.chat);
      expect(after.local, before.local);
      expect(after.errorCode, ErrorCode.deviceDenied);
      // A resumed participant keeps their place.
      expect(ids(after), [ptc(ana), ptc(me), ptc(bo)]);
    });

    test('puts a participant who enters from zero again at the end', () {
      final before = joined([
        {'t': 'joined', 'participant': boJson}
      ]);
      final after = reduce(before, welcomeMessage(others: [anaJson, boJson]));
      expect(ids(after), [ptc(ana), ptc(bo), ptc(me)]);
    });

    test('closed sets phase left with its reason', () {
      for (final reason in LeftReason.values) {
        final state = reduce(joined(), {'t': 'closed', 'reason': reason.name});
        expect(state.phase, Phase.left);
        expect(state.leftReason, reason);
      }
    });

    test('returns the same object when nothing changes', () {
      final state = joined([trackAdded(trackJson('t1', ana)), hand(ana, true), speakers([ptc(ana)])]);
      final nothing = <Map<String, dynamic>>[
        {'t': 'joined', 'participant': anaJson},
        {'t': 'updated', 'participant': anaJson},
        {'t': 'updated', 'participant': boJson}, // unknown
        {'t': 'left', 'participantId': ptc(bo)},
        trackAdded(trackJson('t1', ana)),
        {'t': 'trackRemoved', 'trackId': 't9'},
        {'t': 'trackMuted', 'trackId': 't1', 'muted': false},
        {'t': 'trackMuted', 'trackId': 't9', 'muted': true},
        speakers([ptc(ana)]),
        hand(ana, true),
        hand(bo, false),
        {'t': 'warningCleared'},
        // Messages for other parts of the client.
        {'t': 'screenCodec', 'codec': 'vp8'},
        {'t': 'published', 'sdp': 'v=0', 'tracks': <Object>[]},
        {'t': 'offer', 'offerId': 'o1', 'sdp': 'v=0', 'tracks': <Object>[], 'newSession': true},
        {'t': 'viewing', 'video': <Object>[], 'failed': <Object>[]},
        {'t': 'command', 'action': 'mute'},
        {'t': 'error', 'code': 'RATE_LIMITED', 'message': 'slow down'},
      ];
      for (final message in nothing) {
        expect(reduce(state, message), same(state), reason: '${message['t']}');
      }
      final closed = reduce(state, {'t': 'closed', 'reason': 'ended'});
      expect(reduce(closed, {'t': 'closed', 'reason': 'ended'}), same(closed));
      final warned = reduce(state, warning);
      expect(reduce(warned, warning), same(warned));
    });

    test('reads what it can of a welcome that lacks a part', () {
      final bare = reduce(MeetingState.initial, {
        't': 'welcome',
        'self': {'participantId': ptc(me)},
      });
      expect(bare.phase, Phase.joined);
      expect(ids(bare), [ptc(me)]);
      expect(bare.tracks, isEmpty);
      expect(bare.hands, isEmpty);
      expect(bare.permissions, MeetingState.initial.permissions);

      final spotty = reduce(MeetingState.initial, {
        ...welcomeMessage(),
        'meeting': {
          'permissions': {'canUnmute': false}
        },
        'participants': [anaJson, {'name': 'nobody'}, 7],
        'tracks': [trackJson('t1', ana), {'trackId': 't2'}],
        'hands': [ptc(ana), 7],
        'grants': 'all',
      });
      expect(ids(spotty), [ptc(ana), ptc(me)]);
      expect(spotty.tracks.single.trackId, 't1');
      expect(spotty.hands, [ptc(ana)]);
      expect(spotty.permissions.canUnmute, isFalse);
      expect(spotty.permissions.canChat, isTrue);
      expect(spotty.grants, isNull);
    });

    test('survives values a newer room might send', () {
      final joined = reduce(MeetingState.initial,
          welcomeMessage(others: [participantJson(2)], tracks: [trackJson('t1', 2, kind: 'hologram')]));
      expect(joined.tracks.single.kind, TrackKind.unknown);
      expect(reduce(joined, {'t': 'closed', 'reason': 'maintenance'}).leftReason, LeftReason.error);
      expect(reduce(joined, {'t': 'recordingState', 'state': 'paused'}), same(joined));
      expect(reduce(joined, {'t': 'joined'}), same(joined)); // no participant: dropped
      expect(reduce(joined, {'t': 'joined', 'participant': {'participantId': 7}}), same(joined));
      expect(reduce(joined, {'t': 'somethingNew', 'x': 1}), same(joined));
      expect(reduce(joined, {'t': 42}), same(joined));
      final newRole = reduce(joined, {'t': 'joined', 'participant': participantJson(3, role: 'observer')});
      expect(newRole.participants.last.role, Role.participant);
    });
  });

  group('grants', () {
    MeetingState lesson([List<Map<String, Object?>>? grants]) => reduce(
          MeetingState.initial,
          welcomeMessage(
            others: [anaJson, boJson],
            meeting: {
              'title': null,
              'permissions': {'canUnmute': false, 'canVideo': false, 'canShareScreen': false, 'canChat': true},
            },
            grants: grants,
          ),
        );
    Map<String, dynamic> granted(int who, List<String> kinds) =>
        {'t': 'granted', 'participantId': ptc(who), 'kinds': kinds};

    test('are unknown in a room that does not announce them', () {
      final state = lesson();
      expect(state.grants, isNull);
      // A message of a newer room is still taken: the room is the one that knows.
      expect(reduce(state, granted(bo, ['audio'])).grants, {
        ptc(bo): [MediaKind.audio]
      });
    });

    test('come with the welcome and follow each change', () {
      final state = lesson([
        {'participantId': ptc(bo), 'kinds': ['audio']}
      ]);
      expect(state.grants, {
        ptc(bo): [MediaKind.audio]
      });
      final more = reduce(state, granted(me, ['audio', 'camera']));
      expect(more.grants, {
        ptc(bo): [MediaKind.audio],
        ptc(me): [MediaKind.audio, MediaKind.camera],
      });
      expect(state.grants!.keys, [ptc(bo)], reason: 'the input is left alone');
      expect(reduce(more, granted(me, ['audio', 'camera'])), same(more));
      final less = reduce(more, granted(bo, []));
      expect(less.grants, {
        ptc(me): [MediaKind.audio, MediaKind.camera]
      });
      expect(reduce(less, granted(bo, [])), same(less));
      // Whoever leaves takes their grant along.
      expect(reduce(less, {'t': 'joined', 'participant': meJson}).grants, isNotEmpty);
      expect(reduce(more, {'t': 'left', 'participantId': ptc(bo)}).grants!.keys, [ptc(me)]);
      // A new welcome is the whole truth again.
      expect(reduce(less, welcomeMessage(grants: [])).grants, isEmpty);
    });

    test('decide, with the role and the meeting\'s permissions, what one may use', () {
      List<bool> uses(MeetingState state) => [for (final kind in MediaKind.values) mayUse(state, kind)];
      final state = lesson([
        {'participantId': ptc(me), 'kinds': ['audio']}
      ]);
      expect(uses(state), [true, false, false]);
      final all = reduce(state, granted(me, ['audio', 'camera', 'screen']));
      expect(uses(all), [true, true, true]);
      expect(uses(reduce(all, granted(me, []))), [false, false, false]);
      // Someone else's grant is not mine; a host needs none.
      final theirs = lesson([
        {'participantId': ptc(bo), 'kinds': ['audio']}
      ]);
      expect(mayUse(theirs, MediaKind.audio), isFalse);
      expect(mayUse(theirs, MediaKind.audio, ptc(bo)), isTrue);
      expect(mayUse(theirs, MediaKind.camera, ptc(ana)), isTrue);
      expect(mayUse(theirs, MediaKind.camera, 'ptc_unknown'), isFalse);
    });
  });
}
