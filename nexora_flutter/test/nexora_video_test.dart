// What a box of video asks for and what it shows.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora_flutter/nexora_flutter.dart';

import 'fake_client.dart';

MeetingState meeting({bool muted = false, String? picture}) => MeetingState(
      phase: Phase.joined,
      participants: [
        Participant(participantId: 'ptc_ana', name: 'Ana Pérez', role: Role.participant, picture: picture),
      ],
      tracks: [
        Track(trackId: 't1', participantId: 'ptc_ana', kind: TrackKind.camera, muted: muted),
        const Track(trackId: 't2', participantId: 'ptc_ana', kind: TrackKind.screen, muted: false),
      ],
    );

const cameraTile = ViewTile(participantId: 'ptc_ana', kind: MediaKind.camera, width: 120, height: 90);

void main() {
  late FakeClient client;
  setUp(() => client = FakeClient(meeting()));

  Widget box({double width = 120, double height = 90, MediaKind kind = MediaKind.camera}) => SizedBox(
        width: width,
        height: height,
        child: NexoraVideo(client, participantId: 'ptc_ana', kind: kind),
      );

  Future<void> show(WidgetTester tester, Widget child, {bool frames = true}) async {
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: NexoraVideoSurface(builder: fakeSurface(frames: frames), child: Center(child: child)),
    ));
    await tester.pump();
  }

  testWidgets('a box on screen is asked for with its size', (tester) async {
    await show(tester, box());
    expect(client.shown, [
      [cameraTile]
    ]);
  });

  testWidgets('two boxes make one request with both', (tester) async {
    await show(tester, Column(mainAxisSize: MainAxisSize.min, children: [box(), box(kind: MediaKind.screen)]));
    expect(client.shown, [
      [cameraTile, const ViewTile(participantId: 'ptc_ana', kind: MediaKind.screen, width: 120, height: 90)]
    ]);
  });

  testWidgets('a box that goes away is no longer asked for', (tester) async {
    await show(tester, box());
    await show(tester, const SizedBox());
    expect(client.shown.last, isEmpty);
    expect(client.shown, hasLength(2));
  });

  testWidgets('a box that changes size asks again with the new one', (tester) async {
    await show(tester, box());
    await show(tester, box(width: 400, height: 600));
    expect(client.shown.last,
        [const ViewTile(participantId: 'ptc_ana', kind: MediaKind.camera, width: 400, height: 600)]);
  });

  testWidgets('a box of no size is not asked for', (tester) async {
    await show(tester, box(width: 0, height: 0));
    expect(client.shown, isEmpty);

    await show(tester, box());
    await show(tester, box(width: 0, height: 0));
    expect(client.shown.last, isEmpty);
  });

  testWidgets('a box on a page covered by another one is not asked for, until it is seen again', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(NexoraVideoSurface(
      builder: fakeSurface(),
      child: WidgetsApp(
        color: const Color(0xFF000000),
        navigatorKey: navigator,
        onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => Center(child: box())),
      ),
    ));
    await tester.pumpAndSettle();
    expect(client.shown.last, [cameraTile]);

    unawaited(navigator.currentState!.push(PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox.expand())));
    await tester.pumpAndSettle();
    expect(client.shown.last, isEmpty);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(client.shown.last, [cameraTile]);
  });

  testWidgets('shows the video that was already there when the box appears', (tester) async {
    client.video('ptc_ana', MediaKind.camera, 'cam');
    await show(tester, box());
    expect(find.text('video:cam cover'), findsOneWidget);
    expect(find.text('AP'), findsNothing);
  });

  testWidgets('shows the video that arrives after the box', (tester) async {
    await show(tester, box());
    expect(find.text('AP'), findsOneWidget);

    client.video('ptc_ana', MediaKind.camera, 'cam');
    await tester.pump();
    await tester.pump();

    expect(find.text('video:cam cover'), findsOneWidget);
    expect(find.text('AP'), findsNothing);
  });

  testWidgets('shows a shared screen whole', (tester) async {
    client.video('ptc_ana', MediaKind.screen, 'scr');
    await show(tester, box(kind: MediaKind.screen));
    expect(find.text('video:scr contain'), findsOneWidget);
  });

  testWidgets('keeps the initials on top until the first frame is drawn', (tester) async {
    client.video('ptc_ana', MediaKind.camera, 'cam');
    await show(tester, box(), frames: false);
    expect(find.text('video:cam cover'), findsOneWidget);
    expect(find.text('AP'), findsOneWidget);
  });

  testWidgets('shows the initials while the camera is muted, and after the video goes', (tester) async {
    client.video('ptc_ana', MediaKind.camera, 'cam');
    await show(tester, box());

    client.become(meeting(muted: true));
    await tester.pump();
    expect(find.text('video:cam cover'), findsNothing);
    expect(find.text('AP'), findsOneWidget);

    client.become(meeting());
    await tester.pump();
    await tester.pump();
    expect(find.text('video:cam cover'), findsOneWidget);

    client.video('ptc_ana', MediaKind.camera, null);
    await tester.pump();
    expect(find.text('video:cam cover'), findsNothing);
    expect(find.text('AP'), findsOneWidget);
  });

  group('one\'s own box', () {
    MeetingState mine({bool camera = true, CameraFacing facing = CameraFacing.front}) => meeting().copyWith(
          self: () => const Participant(participantId: 'ptc_me', name: 'Juan Mora', role: Role.participant),
          local: LocalMedia(camera: camera, facing: facing),
        );

    Widget ownBox() => SizedBox(width: 120, height: 90, child: NexoraVideo(client, participantId: 'ptc_me'));

    testWidgets('one\'s own camera is mirrored with the front camera and not with the back one', (tester) async {
      client.become(mine());
      client.video('ptc_me', MediaKind.camera, 'mine');
      await show(tester, ownBox());
      expect(find.text('video:mine cover mirrored'), findsOneWidget);
      expect(find.text('JM'), findsNothing);

      client.become(mine(facing: CameraFacing.back));
      await tester.pump();
      expect(find.text('video:mine cover'), findsOneWidget);
    });

    testWidgets('the camera of someone else is never mirrored', (tester) async {
      client.become(mine());
      client.video('ptc_ana', MediaKind.camera, 'cam');
      await show(tester, box());
      expect(find.text('video:cam cover'), findsOneWidget);
    });

    testWidgets('one\'s own box asks the room for nothing', (tester) async {
      client.become(mine());
      client.video('ptc_me', MediaKind.camera, 'mine');
      await show(tester, ownBox());
      expect(client.shown, isEmpty);

      await show(tester, Column(mainAxisSize: MainAxisSize.min, children: [ownBox(), box()]));
      expect(client.shown, [
        [cameraTile]
      ]);
    });

    testWidgets('one\'s own box shows who it is while the camera is off', (tester) async {
      client.become(mine(camera: false));
      await show(tester, ownBox());
      expect(find.text('JM'), findsOneWidget);

      // On, the camera shows; out of sight the phone lets it go, and the box says who it is again.
      client.become(mine());
      client.video('ptc_me', MediaKind.camera, 'mine');
      await tester.pump();
      await tester.pump();
      expect(find.text('video:mine cover mirrored'), findsOneWidget);
      expect(find.text('JM'), findsNothing);

      client.video('ptc_me', MediaKind.camera, null);
      await tester.pump();
      expect(find.text('video:mine cover mirrored'), findsNothing);
      expect(find.text('JM'), findsOneWidget);
    });

    testWidgets('a camera that is open but turned off is not shown', (tester) async {
      // The phone answered after the person turned it off: the state says off, and that is what counts.
      client.become(mine(camera: false));
      client.video('ptc_me', MediaKind.camera, 'mine');
      await show(tester, ownBox());
      expect(find.text('video:mine cover mirrored'), findsNothing);
      expect(find.text('JM'), findsOneWidget);
    });
  });

  testWidgets('shows the picture of a person who has one', (tester) async {
    client.become(meeting(picture: 'https://example.com/ana.png'));
    await show(tester, box());
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as NetworkImage).url, 'https://example.com/ana.png');
  });
}
