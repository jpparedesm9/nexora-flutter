// Who is on stage. The following of the voice is a port of the web client's follow.test.ts.
import 'package:nexora_client/nexora_client.dart';
import 'package:test/test.dart';

import 'fakes.dart';

final t0 = DateTime.utc(2026);
DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

const everyone = ['ptc_2', 'ptc_3', 'ptc_4'];
Follow step(Follow previous, List<String> speakers, int ms) => followSpeaker(previous, speakers, everyone, at(ms));

Participant person(int n, {Role role = Role.participant}) =>
    Participant(participantId: ptc(n), name: 'Person $n', role: role);

Track screenOf(int n, {bool muted = false}) =>
    Track(trackId: 'scr-$n', participantId: ptc(n), kind: TrackKind.screen, muted: muted);

/// A meeting where oneself is person 1.
MeetingState meeting(List<Participant> others, {List<Track> tracks = const [], Map<String, List<MediaKind>>? grants}) {
  final self = person(1);
  return MeetingState(
    phase: Phase.joined,
    self: self,
    participants: [...others, self],
    tracks: tracks,
    grants: grants,
  );
}

StageTile camera(int n) => (participantId: ptc(n), kind: MediaKind.camera);

void main() {
  group('followSpeaker', () {
    test('takes the first voice at once and keeps it when nobody speaks', () {
      final first = step(Follow.none, ['ptc_3'], 1000);
      expect(first.current, 'ptc_3');
      expect(first.checkAt, isNull);
      final quiet = step(first, [], 60000);
      expect(quiet.current, 'ptc_3');
      expect(quiet.checkAt, isNull);
    });

    test('changes only to a voice that has been steady, and not before the hold has passed', () {
      var follow = step(Follow.none, ['ptc_2'], 0);
      follow = step(follow, ['ptc_3'], 500);
      expect(follow.current, 'ptc_2');
      expect(follow.candidate, 'ptc_3');
      expect(follow.checkAt, at(4000));
      follow = step(follow, ['ptc_3'], 1500);
      expect(follow.current, 'ptc_2');
      follow = step(follow, ['ptc_3'], 4000);
      expect(follow.current, 'ptc_3');
      expect(follow.candidate, isNull);
      expect(follow.since, at(4000));
    });

    test('ignores a short interruption', () {
      var follow = step(Follow.none, ['ptc_2'], 0);
      follow = step(follow, ['ptc_3'], 10000); // a cough
      follow = step(follow, [], 10300);
      expect(follow.candidate, isNull);
      expect(follow.checkAt, isNull);
      follow = step(follow, ['ptc_3'], 10900);
      follow = step(follow, ['ptc_3'], 11000);
      expect(follow.current, 'ptc_2');
      follow = step(follow, ['ptc_3'], 11900);
      expect(follow.current, 'ptc_3');
    });

    test('stays with whoever is on stage while they keep speaking', () {
      var follow = step(Follow.none, ['ptc_2'], 0);
      follow = step(follow, ['ptc_3', 'ptc_2'], 20000);
      follow = step(follow, ['ptc_3', 'ptc_2'], 40000);
      expect(follow.current, 'ptc_2');
      expect(follow.candidate, isNull);
    });

    test('never follows someone who cannot be on stage, and lets go of someone who left', () {
      expect(step(Follow.none, ['ptc_1'], 0).current, isNull);
      final follow = step(Follow.none, ['ptc_2'], 0);
      final gone = followSpeaker(follow, [], ['ptc_3', 'ptc_4'], at(100));
      expect(gone.current, isNull);
      expect(followSpeaker(gone, ['ptc_4'], ['ptc_3', 'ptc_4'], at(200)).current, 'ptc_4');
    });

    test('never changes more often than the hold, whatever the voices do', () {
      var follow = Follow.none;
      var changes = 0;
      String? last;
      for (var now = 0; now <= 60000; now += 100) {
        final turn = (now ~/ 700).isEven ? 'ptc_2' : 'ptc_3';
        follow = step(follow, now % 2300 < 400 ? ['ptc_4', turn] : [turn], now);
        if (follow.current != last) {
          changes++;
          last = follow.current;
        }
      }
      expect(changes, lessThanOrEqualTo(1 + 60000 ~/ followHold.inMilliseconds));
    });
  });

  group('stageOf', () {
    test('a shared screen goes big, and its owner is still in the strip', () {
      final stage = stageOf(meeting([person(2), person(3)], tracks: [screenOf(3)]), followed: ptc(2));
      expect(stage.main, (participantId: ptc(3), kind: MediaKind.screen));
      expect(stage.strip, [ptc(2), ptc(3)]);
      expect(stage.more, 0);
    });

    test('without a screen, whoever is followed goes big and is not repeated', () {
      final stage = stageOf(meeting([person(2), person(3), person(4)]), followed: ptc(3));
      expect(stage.main, camera(3));
      expect(stage.strip, [ptc(2), ptc(4)]);
    });

    test('nobody followed: the first host, else the first other person', () {
      expect(stageOf(meeting([person(2), person(3, role: Role.host)])).main, camera(3));
      expect(stageOf(meeting([person(2), person(3)])).main, camera(2));
      // Someone followed who has left counts as nobody.
      expect(stageOf(meeting([person(2), person(3)]), followed: ptc(9)).main, camera(2));
    });

    test('alone: nothing big', () {
      final stage = stageOf(meeting([]));
      expect(stage.main, isNull);
      expect(stage.strip, isEmpty);
      expect(stage.more, 0);
    });

    test('the strip is hosts, then who was given the floor, then join order; three at most', () {
      final state = meeting(
        [person(2), person(3), person(4), person(5, role: Role.host), person(6), person(7)],
        grants: {
          ptc(4): [MediaKind.audio],
          ptc(3): [],
        },
      );
      final stage = stageOf(state, followed: ptc(7));
      expect(stage.strip, [ptc(5), ptc(4), ptc(2)]);
      expect(stage.more, 2); // 3 and 6
    });

    test('oneself is never on stage nor in the strip', () {
      final state = meeting([person(2)], tracks: [screenOf(1)]);
      final stage = stageOf(state, followed: ptc(1));
      expect(stage.main, camera(2));
      expect(stage.strip, isEmpty);
    });

    test('with one\'s own camera on, the strip has two others and oneself', () {
      final people = [person(2), person(3), person(4), person(5), person(6)];
      final showing = meeting(people).copyWith(local: const LocalMedia(camera: true));
      final stage = stageOf(showing, followed: ptc(2));
      expect(stage.main, camera(2));
      expect(stage.strip, [ptc(3), ptc(4)]);
      expect(stage.self, isTrue);
      expect(stage.more, 2); // 5 and 6

      // Alone, one's own box is still there.
      final alone = stageOf(meeting([]).copyWith(local: const LocalMedia(camera: true)));
      expect(alone.main, isNull);
      expect(alone.strip, isEmpty);
      expect(alone.self, isTrue);
    });

    test('without it nothing changes', () {
      final people = [person(2), person(3), person(4), person(5), person(6)];
      final stage = stageOf(meeting(people).copyWith(local: const LocalMedia(audio: true)), followed: ptc(2));
      expect(stage.strip, [ptc(3), ptc(4), ptc(5)]);
      expect(stage.self, isFalse);
      expect(stage.more, 1);
    });

    test('once the screen is muted or gone, the speaker is big again', () {
      final people = [person(2), person(3)];
      expect(stageOf(meeting(people, tracks: [screenOf(3, muted: true)]), followed: ptc(2)).main, camera(2));
      expect(stageOf(meeting(people), followed: ptc(2)).main, camera(2));
    });
  });
}
