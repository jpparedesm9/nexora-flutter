// What the meeting screen shows and does.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexora_flutter/nexora_flutter.dart';

import 'meeting_fake_client.dart';

const me = Participant(participantId: 'ptc_me', name: 'Yo', role: Role.participant);
const ana = Participant(participantId: 'ptc_ana', name: 'Ana', role: Role.participant);
const beto = Participant(participantId: 'ptc_beto', name: 'Beto', role: Role.participant);
const carla = Participant(participantId: 'ptc_carla', name: 'Carla', role: Role.participant);
const dani = Participant(participantId: 'ptc_dani', name: 'Dani', role: Role.participant);
const eva = Participant(participantId: 'ptc_eva', name: 'Eva', role: Role.participant);

Track screenOf(Participant person) => Track(
      trackId: 'scr-${person.participantId}',
      participantId: person.participantId,
      kind: TrackKind.screen,
      muted: false,
    );

/// A meeting with oneself and [others].
MeetingState meeting(List<Participant> others, {List<Track> tracks = const [], List<Participant> speaking = const []}) =>
    MeetingState(
      phase: Phase.joined,
      self: me,
      participants: [me, ...others],
      tracks: tracks,
      speakers: [for (final person in speaking) person.participantId],
    );

final stage = find.byKey(const Key('nexora-stage'));
final mic = find.byKey(const Key('nexora-mic'));
final camera = find.byKey(const Key('nexora-camera'));
final flip = find.byKey(const Key('nexora-flip'));
final hand = find.byKey(const Key('nexora-hand'));
final leave = find.byKey(const Key('nexora-leave'));
Finder handOf(Participant person) => find.byKey(Key('nexora-hand-${person.participantId}'));

/// A meeting where nobody may show their camera unless a host gives them the floor.
const classroom = Permissions(canUnmute: false, canVideo: false, canShareScreen: false, canChat: true);
Finder small(Participant person) => find.byKey(Key('nexora-strip-${person.participantId}'));
Finder inside(Finder box, String text) => find.descendant(of: box, matching: find.text(text));

void main() {
  late FakeClient client;
  late int lefts;
  late List<bool> awake;

  setUp(() {
    client = FakeClient();
    lefts = 0;
    awake = [];
  });

  Future<void> open(WidgetTester tester, {Size size = const Size(390, 844), String language = 'es'}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localeTestValue = Locale(language);
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    await tester.pumpWidget(NexoraVideoSurface(
      builder: fakeSurface,
      child: MaterialApp(
        home: NexoraMeetingScreen(
          client,
          onLeft: () => lefts++,
          keepAwake: (on) async => awake.add(on),
          now: tester.binding.clock.now,
        ),
      ),
    ));
    await tester.pump();
  }

  Future<void> become(WidgetTester tester, MeetingState state) async {
    client.become(state);
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('joins with the microphone off, once', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    await become(tester, meeting([ana, beto]));
    expect(client.joins, [false]);
  });

  testWidgets('shows the shared screen big and three cameras small, and counts the rest', (tester) async {
    client
      ..state = meeting([ana, beto, carla, dani, eva], tracks: [screenOf(beto)])
      ..video(beto.participantId, MediaKind.screen, 'scr');
    await open(tester);

    expect(inside(stage, 'video:scr'), findsOneWidget);
    expect(inside(stage, 'Beto comparte su pantalla'), findsOneWidget);
    expect(find.descendant(of: stage, matching: find.byType(InteractiveViewer)), findsOneWidget);
    expect(small(ana), findsOneWidget);
    expect(small(beto), findsOneWidget);
    expect(small(carla), findsOneWidget);
    expect(small(dani), findsNothing);
    expect(inside(small(carla), '+2'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
  });

  testWidgets('the big one follows who speaks after a second', (tester) async {
    client.state = meeting([ana, beto], speaking: [ana]);
    await open(tester);
    expect(inside(stage, 'Ana'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await become(tester, meeting([ana, beto], speaking: [beto]));
    expect(inside(stage, 'Ana'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(inside(stage, 'Beto'), findsOneWidget);
    expect(small(ana), findsOneWidget);
    expect(small(beto), findsNothing);
  });

  testWidgets('goes back to who speaks when the screen is no longer shared', (tester) async {
    client
      ..state = meeting([ana, beto], tracks: [screenOf(beto)], speaking: [ana])
      ..video(beto.participantId, MediaKind.screen, 'scr');
    await open(tester);
    expect(find.text('video:scr'), findsOneWidget);

    await become(tester, meeting([ana, beto], speaking: [ana]));

    expect(find.text('video:scr'), findsNothing);
    expect(inside(stage, 'Ana'), findsOneWidget);
  });

  testWidgets('says it is waiting when nobody else is there', (tester) async {
    client.state = meeting([]);
    await open(tester);
    expect(find.text('Esperando a los demás'), findsOneWidget);
    expect(stage, findsNothing);
  });

  testWidgets('says it is connecting, and reconnecting', (tester) async {
    client.state = const MeetingState(phase: Phase.connecting);
    await open(tester);
    expect(find.text('Conectando…'), findsOneWidget);

    await become(tester, meeting([ana]).copyWith(phase: Phase.reconnecting));
    expect(find.text('Reconectando…'), findsOneWidget);
    expect(stage, findsOneWidget);
  });

  testWidgets('speaks English on a phone that is not in Spanish', (tester) async {
    client.state = meeting([]);
    await open(tester, language: 'fr');
    expect(find.text('Waiting for others'), findsOneWidget);
    expect(find.byTooltip('Leave'), findsOneWidget);
  });

  testWidgets('says that the meeting is being recorded', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    expect(find.textContaining('Graba'), findsNothing);

    for (final recording in [Recording.starting, Recording.on]) {
      await become(tester, meeting([ana]).copyWith(recording: recording));
      expect(find.text('Grabando'), findsOneWidget);
    }
    await become(tester, meeting([ana]).copyWith(recording: Recording.interrupted));
    expect(find.text('Grabación interrumpida'), findsOneWidget);
    await become(tester, meeting([ana]));
    expect(find.textContaining('Graba'), findsNothing);
  });

  testWidgets('marks in each box who is muted and who speaks', (tester) async {
    client.state = meeting(
      [ana, beto],
      tracks: [Track(trackId: 'a1', participantId: ana.participantId, kind: TrackKind.audio, muted: false)],
      speaking: [ana],
    );
    await open(tester);
    final speaking = find.byKey(const Key('nexora-speaking'));

    expect(find.descendant(of: stage, matching: find.byIcon(Icons.mic_off)), findsNothing);
    expect(find.descendant(of: small(beto), matching: find.byIcon(Icons.mic_off)), findsOneWidget);
    expect(find.descendant(of: stage, matching: speaking), findsOneWidget);
    expect(find.descendant(of: small(beto), matching: speaking), findsNothing);
  });

  testWidgets('the microphone button turns it on and off', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    await tester.tap(find.byTooltip('Abrir micrófono'));
    await become(tester, meeting([ana]).copyWith(local: const LocalMedia(audio: true)));
    await tester.tap(find.byTooltip('Silenciar'));
    expect(client.enabled, [(MediaKind.audio, true), (MediaKind.audio, false)]);
  });

  testWidgets('says why when speaking is not allowed, until a host gives the floor', (tester) async {
    client.state = meeting([ana]).copyWith(permissions: classroom);
    await open(tester);
    expect(tester.widget<IconButton>(mic).onPressed, isNull);
    expect(find.text('No tienes permiso para hablar'), findsOneWidget);

    await become(
      tester,
      meeting([ana]).copyWith(
        permissions: classroom,
        grants: () => {
          me.participantId: [MediaKind.audio]
        },
      ),
    );
    expect(tester.widget<IconButton>(mic).onPressed, isNotNull);
    expect(find.text('No tienes permiso para hablar'), findsNothing);
    expect(client.enabled, isEmpty);
  });

  testWidgets('says why the microphone did not work', (tester) async {
    client.state = meeting([ana]).copyWith(errorCode: () => ErrorCode.deviceDenied);
    await open(tester);
    expect(find.text('El teléfono no permite usar el micrófono'), findsOneWidget);

    await become(tester, meeting([ana]).copyWith(errorCode: () => ErrorCode.deviceMissing));
    expect(find.text('No hay micrófono'), findsOneWidget);

    const failed = MediaError(id: 1, kind: MediaKind.audio, code: MediaErrorCode.connectionFailed);
    await become(tester, meeting([ana]).copyWith(mediaErrors: {MediaKind.audio: failed}));
    expect(find.text('No se pudo enviar el micrófono'), findsOneWidget);

    await become(
      tester,
      meeting([ana]).copyWith(mediaErrors: {MediaKind.audio: failed}, local: const LocalMedia(audio: true)),
    );
    expect(find.text('No se pudo enviar el micrófono'), findsNothing);
  });

  testWidgets('calls onLeft once when the person leaves', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    await tester.tap(leave);
    await tester.pump();
    await tester.pump();
    await become(tester, client.state.copyWith());
    expect(client.leaves, 1);
    expect(lefts, 1);
  });

  for (final reason in [LeftReason.ended, LeftReason.kicked, LeftReason.suspended, LeftReason.replaced]) {
    testWidgets('calls onLeft when the meeting is over for them (${reason.name})', (tester) async {
      client.state = meeting([ana]);
      await open(tester);
      await become(tester, MeetingState(phase: Phase.left, leftReason: reason));
      expect(lefts, 1);
    });
  }

  for (final (code, text) in [
    (ErrorCode.tokenRejected, 'El enlace de la reunión no es válido o venció'),
    (ErrorCode.unreachable, 'No se pudo conectar'),
    (ErrorCode.roomFull, 'La reunión está llena'),
  ]) {
    testWidgets('when it cannot get in (${code.name}), says why and waits for its button', (tester) async {
      client.state = const MeetingState(phase: Phase.connecting);
      await open(tester);
      await become(tester, MeetingState(phase: Phase.left, leftReason: LeftReason.error, errorCode: code));
      expect(find.text(text), findsOneWidget);
      expect(lefts, 0);

      await tester.tap(find.text('Salir'));
      expect(lefts, 1);
    });
  }

  for (final (moment, state) in [
    ('while getting in', const MeetingState(phase: Phase.connecting)),
    ('from inside', meeting([ana])),
  ]) {
    testWidgets('closing the screen $moment leaves the meeting', (tester) async {
      client.state = state;
      await open(tester);
      await close(tester);
      expect(client.leaves, 1);
      expect(lefts, 0);
    });
  }

  testWidgets('keeps the phone awake while it is on screen, and stops after', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    expect(awake, [true]);
    await close(tester);
    expect(awake, [true, false]);
  });

  testWidgets('lets the phone sleep once the meeting is over', (tester) async {
    client.state = meeting([ana]);
    await open(tester);
    await become(tester, const MeetingState(phase: Phase.left, leftReason: LeftReason.ended));
    expect(awake, [true, false]);
  });

  testWidgets('in landscape a shared screen takes the whole area', (tester) async {
    client.state = meeting([ana, beto], tracks: [screenOf(beto)]);
    await open(tester, size: const Size(844, 390));
    expect(tester.getSize(stage), const Size(844, 390));
    expect(small(ana), findsNothing);
    expect(leave, findsOneWidget);
  });

  testWidgets('in landscape the recording notice has a dark backing over the shared screen', (tester) async {
    client.state = meeting([beto], tracks: [screenOf(beto)]).copyWith(recording: Recording.on);
    await open(tester, size: const Size(844, 390));
    final backing = find.ancestor(of: find.text('Grabando'), matching: find.byKey(const Key('nexora-overlay-header')));
    expect(backing, findsOneWidget);
    expect((tester.widget<DecoratedBox>(backing).decoration as BoxDecoration).color, Colors.black54);
  });

  testWidgets('in landscape a tap puts the buttons away from the shared screen, and another brings them back',
      (tester) async {
    client.state = meeting([beto], tracks: [screenOf(beto)]).copyWith(recording: Recording.on);
    await open(tester, size: const Size(844, 390));

    await tester.tapAt(const Offset(422, 150));
    await tester.pump(const Duration(milliseconds: 500));
    expect(leave, findsNothing);
    expect(mic, findsNothing);
    expect(find.text('Grabando'), findsOneWidget); // never put away

    await tester.tapAt(const Offset(422, 150));
    await tester.pump(const Duration(milliseconds: 500));
    expect(leave, findsOneWidget);
    expect(mic, findsOneWidget);
  });

  testWidgets('in landscape without a shared screen the small ones stay', (tester) async {
    client.state = meeting([ana, beto]);
    await open(tester, size: const Size(844, 390));
    expect(small(beto), findsOneWidget);
  });

  group('camera, flip and hand', () {
    const showing = LocalMedia(camera: true);

    testWidgets('the camera button turns the camera on and off', (tester) async {
      client.state = meeting([ana]);
      await open(tester);
      await tester.tap(find.byTooltip('Encender cámara'));
      await become(tester, meeting([ana]).copyWith(local: showing));
      await tester.tap(find.byTooltip('Apagar cámara'));
      expect(client.enabled, [(MediaKind.camera, true), (MediaKind.camera, false)]);
    });

    testWidgets('in a class the camera button is off and says to raise the hand', (tester) async {
      client.state = meeting([ana]).copyWith(permissions: classroom, grants: () => const {});
      await open(tester);
      expect(tester.widget<IconButton>(camera).onPressed, isNull);
      expect(
        find.text('Levanta la mano: el anfitrión te da la palabra para encender la cámara'),
        findsOneWidget,
      );
      expect(find.text('Esta reunión no permite cámaras'), findsNothing);
    });

    testWidgets('without grants it says the meeting does not allow cameras, and the hand can still be raised',
        (tester) async {
      client.state = meeting([ana]).copyWith(permissions: classroom);
      await open(tester);
      expect(tester.widget<IconButton>(camera).onPressed, isNull);
      expect(find.text('Esta reunión no permite cámaras'), findsOneWidget);
      expect(find.textContaining('Levanta la mano'), findsNothing);
      await tester.tap(hand);
      expect(client.hands, [true]);
    });

    testWidgets('after the host gives the floor the camera button works', (tester) async {
      client.state = meeting([ana]).copyWith(permissions: classroom, grants: () => const {});
      await open(tester);
      await become(
        tester,
        meeting([ana]).copyWith(
          permissions: classroom,
          grants: () => {
            me.participantId: [MediaKind.camera]
          },
        ),
      );
      expect(find.textContaining('Levanta la mano'), findsNothing);
      expect(client.enabled, isEmpty); // nothing turns on by itself
      await tester.tap(camera);
      expect(client.enabled, [(MediaKind.camera, true)]);
    });

    testWidgets('a camera that is on can be turned off even if it is no longer allowed', (tester) async {
      client.state = meeting([ana]).copyWith(permissions: classroom, local: showing);
      await open(tester);
      expect(find.text('Esta reunión no permite cámaras'), findsNothing);
      await tester.tap(camera);
      expect(client.enabled, [(MediaKind.camera, false)]);
    });

    testWidgets('the flip button is there only with the camera on, and flips', (tester) async {
      client.state = meeting([ana]);
      await open(tester);
      expect(flip, findsNothing);
      await become(tester, meeting([ana]).copyWith(local: showing));
      await tester.tap(find.byTooltip('Girar cámara'));
      expect(client.flips, 1);
    });

    testWidgets('the hand button raises and lowers, and shows which', (tester) async {
      client.state = meeting([ana]);
      await open(tester);
      expect(tester.widget<IconButton>(hand).isSelected, isFalse);
      await tester.tap(find.byTooltip('Levantar la mano'));
      expect(client.hands, [true]);

      await become(tester, meeting([ana]).copyWith(hands: [me.participantId]));
      expect(tester.widget<IconButton>(hand).isSelected, isTrue);
      await tester.tap(find.byTooltip('Bajar la mano'));
      expect(client.hands, [true, false]);
    });

    testWidgets('a raised hand is marked on that person\'s box', (tester) async {
      client.state = meeting([ana, beto, carla]).copyWith(hands: [beto.participantId]);
      await open(tester);
      expect(find.descendant(of: small(beto), matching: handOf(beto)), findsOneWidget);
      expect(handOf(ana), findsNothing);
      expect(handOf(carla), findsNothing);

      // Also on the big box.
      await become(tester, meeting([ana, beto, carla]).copyWith(hands: [ana.participantId]));
      expect(find.descendant(of: stage, matching: handOf(ana)), findsOneWidget);
      expect(handOf(beto), findsNothing);
    });

    testWidgets('one\'s own camera takes the last small box, named You', (tester) async {
      client
        ..state = meeting([ana, beto, carla, dani]).copyWith(local: showing)
        ..video(me.participantId, MediaKind.camera, 'mine');
      await open(tester);
      expect(inside(small(me), 'video:mine'), findsOneWidget);
      expect(inside(small(me), 'Tú'), findsOneWidget);
      expect(small(beto), findsOneWidget);
      expect(small(carla), findsOneWidget);
      expect(small(dani), findsNothing);
      expect(inside(small(carla), '+1'), findsOneWidget); // on the last box of someone else
      expect(tester.getTopLeft(small(me)).dx, greaterThan(tester.getTopLeft(small(carla)).dx));

      // Off again, the three small boxes are the others'.
      await become(tester, meeting([ana, beto, carla, dani]));
      expect(small(me), findsNothing);
      expect(small(dani), findsOneWidget);
    });

    testWidgets('alone with the camera on, one sees oneself', (tester) async {
      client
        ..state = meeting([]).copyWith(local: showing)
        ..video(me.participantId, MediaKind.camera, 'mine');
      await open(tester);
      expect(inside(small(me), 'video:mine'), findsOneWidget);
      expect(find.text('Esperando a los demás'), findsOneWidget);
    });

    testWidgets('says why of the microphone and of the camera when neither could be sent', (tester) async {
      client.state = meeting([ana]).copyWith(mediaErrors: const {
        MediaKind.audio: MediaError(id: 1, kind: MediaKind.audio, code: MediaErrorCode.mediaUnavailable),
        MediaKind.camera: MediaError(id: 2, kind: MediaKind.camera, code: MediaErrorCode.mediaUnavailable),
      });
      await open(tester);
      expect(find.text('No se pudo enviar el micrófono'), findsOneWidget);
      expect(find.text('No se pudo enviar la cámara'), findsOneWidget);
    });

    testWidgets('says why when the phone denies the camera, has none, or it could not be sent', (tester) async {
      MeetingState failed(MediaErrorCode code, {MediaKind kind = MediaKind.camera, LocalMedia? local}) =>
          meeting([ana]).copyWith(mediaErrors: {kind: MediaError(id: 1, kind: kind, code: code)}, local: local);

      client.state = failed(MediaErrorCode.deviceDenied);
      await open(tester);
      expect(find.text('El teléfono no permite usar la cámara'), findsOneWidget);
      expect(find.text('No se pudo enviar el micrófono'), findsNothing); // it was not the microphone

      await become(tester, failed(MediaErrorCode.deviceMissing));
      expect(find.text('No hay cámara'), findsOneWidget);

      await become(tester, failed(MediaErrorCode.connectionFailed));
      expect(find.text('No se pudo enviar la cámara'), findsOneWidget);

      await become(tester, failed(MediaErrorCode.connectionFailed, local: showing));
      expect(find.text('No se pudo enviar la cámara'), findsNothing);

      // A failure of the microphone says nothing of the camera.
      await become(tester, failed(MediaErrorCode.connectionFailed, kind: MediaKind.audio));
      expect(find.text('No se pudo enviar la cámara'), findsNothing);
      expect(find.text('No se pudo enviar el micrófono'), findsOneWidget);
    });

    testWidgets('the five buttons fit one row 320 points wide', (tester) async {
      client.state = meeting([ana]).copyWith(local: showing);
      await open(tester, size: const Size(320, 568));
      final buttons = [mic, camera, flip, hand, leave];
      final centers = [for (final button in buttons) tester.getCenter(button)];
      expect({for (final center in centers) center.dy}, hasLength(1));
      expect([for (final center in centers) center.dx], orderedEquals([...centers.map((c) => c.dx)]..sort()));
      for (final button in buttons) {
        final rect = tester.getRect(button);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
        expect(rect.width, greaterThanOrEqualTo(48)); // a finger fits
      }
      expect(tester.takeException(), isNull);
    });
  });
}
