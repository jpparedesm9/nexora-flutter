// Port of the web client's view.test.ts and the planWants cases of policy.test.ts.
import 'dart:math';

import 'package:nexora_client/nexora_client.dart';
import 'package:test/test.dart';

import 'fakes.dart';

final me = ptc(1);

/// The others, by index: 0 is the first person who is not oneself.
String other(int i) => ptc(i + 2);

typedef Part = ({ViewTile tile, Track track});

Part _part(String prefix, MediaKind kind, String owner, double width, double height,
        {bool muted = false, int priority = 0, String? trackId}) =>
    (
      tile: ViewTile(participantId: owner, kind: kind, width: width, height: height, priority: priority),
      track: Track(
        trackId: trackId ?? '$prefix-$owner',
        participantId: owner,
        kind: kind == MediaKind.camera ? TrackKind.camera : TrackKind.screen,
        muted: muted,
      ),
    );

Part camera(String owner, double width, double height, {bool muted = false, int priority = 0}) =>
    _part('cam', MediaKind.camera, owner, width, height, muted: muted, priority: priority);

Part screen(String owner, double width, double height) => _part('scr', MediaKind.screen, owner, width, height);

List<VideoWant> plan(List<Part> parts, {MediaPolicy? policy, int pageSize = 9, bool hidden = false}) => planWants(
      [for (final p in parts) p.tile],
      [for (final p in parts) p.track],
      selfId: me,
      pageSize: pageSize,
      hidden: hidden,
      policy: policy,
    );

bool isScreen(VideoWant w) => w.trackId.startsWith('scr-');

/// Nominal kbps as the room counts it: cameras by layer, the screen at its fixed rate.
int kbps(List<VideoWant> wants, [MediaPolicy policy = legacyMediaPolicy]) => wants.fold(
    0, (total, w) => total + (isScreen(w) ? screenKbps : policy.layers[w.rid ?? Rid.c]!.kbps));

String layers(List<VideoWant> wants) => wants.map((w) => w.rid?.name ?? 'screen').join();

Rid? ridOf(List<VideoWant> wants, String owner) => wants.where((w) => w.trackId == 'cam-$owner').firstOrNull?.rid;

MediaPolicy profile(
  Map<Rid, MediaLayer> of, {
  required int budget,
  required int cameras,
  int minA = 540,
  MediaRaise raise = MediaRaise.group,
}) =>
    MediaPolicy(
      layers: of,
      minHeightA: minA,
      minHeightB: 240,
      videoBudgetKbps: budget,
      maxCameras: cameras,
      raise: raise,
    );

Map<Rid, MediaLayer> ladder(int a, int b, int c, {List<int> scale = const [1, 2, 4]}) => {
      Rid.a: MediaLayer(kbps: a, scale: scale[0]),
      Rid.b: MediaLayer(kbps: b, scale: scale[1]),
      Rid.c: MediaLayer(kbps: c, scale: scale[2]),
    };

final standard = profile(ladder(800, 300, 100), budget: 1000, cameras: 6);
final eco = profile(ladder(400, 200, 80, scale: [2, 3, 4]), budget: 500, cameras: 3, minA: 360);
final classroom = profile(ladder(600, 300, 100), budget: 800, cameras: 2);

void main() {
  group('planWants', () {
    test('gives 9 small tiles c and stays within 2000 kbps with the screen', () {
      final wants = plan([
        for (var i = 0; i < 9; i++) camera(other(i), 200, 150),
        screen(other(9), 1280, 720),
      ]);
      final cameras = wants.where((w) => !isScreen(w));
      expect(cameras, hasLength(9));
      expect(cameras.every((w) => w.rid == Rid.c), isTrue);
      expect(wants.where(isScreen), hasLength(1));
      expect(kbps(wants), 1850);
    });

    test('raises the largest tile first and never exceeds the budget', () {
      final wants = plan([camera(other(2), 320, 180), camera(other(1), 640, 360), camera(other(0), 1280, 720)]);
      expect(ridOf(wants, other(0)), Rid.a);
      expect(ridOf(wants, other(1)), Rid.b);
      expect(ridOf(wants, other(2)), Rid.c);
      expect(kbps(wants), lessThanOrEqualTo(2000));
    });

    test('falls back to b when a does not fit, and keeps going with later tiles', () {
      final wants = plan([for (var i = 0; i < 4; i++) camera(other(i), 1280, 720)]);
      expect(layers(wants), 'abcc');
      expect(kbps(wants), lessThanOrEqualTo(2000));
    });

    test('gives three large tiles [a, b, b] = 2000', () {
      final wants = plan([for (var i = 0; i < 3; i++) camera(other(i), 1280, 720)]);
      expect(layers(wants), 'abb');
      expect(kbps(wants), 2000);
    });

    test('gives a pinned large tile b when six small tiles follow', () {
      final wants = plan([
        camera(other(0), 1280, 720),
        for (var i = 1; i < 7; i++) camera(other(i), 320, 180),
      ]);
      expect(ridOf(wants, other(0)), Rid.b);
      expect(wants.where((w) => w.rid == Rid.c), hasLength(6));
    });

    test('fits as many b as possible beside the screen and four large tiles', () {
      final wants = plan([screen(other(4), 1280, 720), for (var i = 0; i < 4; i++) camera(other(i), 1280, 720)]);
      expect(wants.where((w) => w.rid == Rid.b), hasLength(3));
      expect(wants.where((w) => w.rid == Rid.c), hasLength(1));
      expect(kbps(wants), 1850);
    });

    test('counts a track once, keeping the larger tile', () {
      final big = camera(other(0), 1280, 720);
      final small = camera(other(0), 320, 180);
      final wants = planWants([small.tile, big.tile], [big.track], selfId: me, pageSize: 9, hidden: false);
      expect(wants, [VideoWant('cam-${other(0)}', Rid.a)]);
    });

    test('wants nothing while hidden', () {
      expect(plan([camera(other(0), 1280, 720), screen(other(1), 1280, 720)], hidden: true), isEmpty);
    });

    test('caps cameras at pageSize and skips self and camera-off tiles', () {
      final wants = plan([
        camera(me, 1280, 720),
        camera(other(11), 1280, 720, muted: true),
        for (var i = 0; i < 10; i++) camera(other(i), 200, 150),
      ], pageSize: 5);
      expect(wants, hasLength(5));
      expect(wants.map((w) => w.trackId), isNot(contains('cam-$me')));
      expect(wants.map((w) => w.trackId), isNot(contains('cam-${other(11)}')));
    });

    test('skips tiles without a track', () {
      final tile = camera(other(0), 1280, 720).tile;
      expect(planWants([tile], const [], selfId: me, pageSize: 9, hidden: false), isEmpty);
    });

    test('a screen and three small cameras ask for the screen and layer c', () {
      final wants = plan([screen(other(0), 390, 600), for (var i = 1; i < 4; i++) camera(other(i), 120, 90)]);
      expect(wants, [VideoWant('scr-${other(0)}'), for (var i = 1; i < 4; i++) VideoWant('cam-${other(i)}', Rid.c)]);
    });

    test('a want travels as the protocol writes it', () {
      expect(const VideoWant('t1').toJson(), {'trackId': 't1'});
      expect(const VideoWant('t2', Rid.b).toJson(), {'trackId': 't2', 'rid': 'b'});
    });
  });

  group('planWants under a policy', () {
    test('standard, speaker view: the speaker at b and three thumbnails at c, 600 kbps', () {
      final wants = plan(
          [camera(other(0), 1280, 720), for (var i = 1; i < 4; i++) camera(other(i), 200, 112)],
          policy: standard);
      expect(layers(wants), 'bccc');
      expect(kbps(wants, standard), 600);
    });

    test('standard: a large tile takes layer a when it fits', () {
      expect(layers(plan([camera(other(0), 1280, 720)], policy: standard)), 'a');
      expect(
          layers(plan([camera(other(0), 1280, 720), camera(other(1), 200, 112), camera(other(2), 200, 112)],
              policy: standard)),
          'acc');
    });

    test('group raising: equal tiles are raised together or not at all', () {
      final four = [for (var i = 0; i < 4; i++) camera(other(i), 640, 360)];
      expect(layers(plan(four, policy: standard)), 'cccc');
      expect(layers(plan(four.sublist(0, 3), policy: standard)), 'bbb');
      final each = profile(ladder(800, 300, 100), budget: 1000, cameras: 6, raise: MediaRaise.each);
      expect(layers(plan(four, policy: each)), 'bbbc');
    });

    test('legacy with nine equal tiles keeps its original plan', () {
      final nine = [for (var i = 0; i < 9; i++) camera(other(i), 426, 240)];
      expect(layers(plan(nine, policy: legacyMediaPolicy)), 'bbccccccc');
      expect(plan(nine), plan(nine, policy: legacyMediaPolicy));
    });

    test('asks for no more cameras than the policy allows, the ones with priority first', () {
      final tiles = [for (var i = 0; i < 5; i++) camera(other(i), 300, 200, priority: i == 4 ? 0 : 1)];
      final wants = plan(tiles, policy: eco);
      expect(wants, hasLength(3));
      expect(wants.first.trackId, 'cam-${other(4)}');
      expect(wants.map((w) => w.trackId).toSet(), {'cam-${other(0)}', 'cam-${other(1)}', 'cam-${other(4)}'});
      expect(plan(tiles, policy: standard, pageSize: 2), hasLength(2));
    });

    test('classroom: the screen and the teacher at b fill the budget; a second camera does not fit', () {
      final wants = plan(
          [screen(other(0), 1280, 720), camera(other(0), 320, 240), camera(other(1), 320, 240)],
          policy: classroom);
      expect(wants.map((w) => w.trackId), ['scr-${other(0)}', 'cam-${other(0)}', 'cam-${other(1)}']);
      expect(layers(wants), 'screencc');
      final one = plan([screen(other(0), 1280, 720), camera(other(0), 320, 240)], policy: classroom);
      expect(layers(one), 'screenb');
      expect(kbps(one, classroom), 800);
    });

    test('eco: a shared screen leaves no room for cameras; without it the layers are the eco ones', () {
      expect(layers(plan([screen(other(0), 1280, 720), camera(other(0), 320, 240)], policy: eco)), 'screen');
      final wants = plan([camera(other(0), 640, 360), camera(other(1), 160, 90)], policy: eco);
      expect(layers(wants), 'ac');
      expect(kbps(wants, eco), 480);
    });

    test('never exceeds the budget or the cameras for 300 random tile sets per policy', () {
      final random = Random(20261207);
      const sizes = [90.0, 120.0, 240.0, 360.0, 540.0, 720.0];
      for (final policy in [legacyMediaPolicy, standard, eco, classroom]) {
        for (var run = 0; run < 300; run++) {
          final parts = [
            for (var i = 0, count = 1 + random.nextInt(11); i < count; i++)
              if (sizes[random.nextInt(sizes.length)] case final size)
                random.nextDouble() < 0.15
                    ? screen(other(i), size * 2, size)
                    : camera(other(i), size * 2, size, priority: random.nextInt(3)),
          ];
          final pageSize = 1 + random.nextInt(9);
          final wants = plan(parts, policy: policy, pageSize: pageSize);
          expect(wants.where((w) => !isScreen(w)).length, lessThanOrEqualTo(min(pageSize, policy.maxCameras)));
          expect(wants.where(isScreen).length, lessThanOrEqualTo(1));
          expect(kbps(wants, policy), lessThanOrEqualTo(policy.videoBudgetKbps));
        }
      }
    });
  });
}
