// The demo's one page: into the meeting on opening, and a way back in after leaving.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexora_demo/main.dart';
import 'package:nexora_flutter/nexora_flutter.dart';

class FakeClient implements NexoraClient {
  @override
  MeetingState state = MeetingState.initial;

  final _changes = StreamController<MeetingState>.broadcast();
  int joins = 0;

  @override
  Stream<MeetingState> get changes => _changes.stream;

  void _become(MeetingState next) {
    state = next;
    _changes.add(next);
  }

  @override
  Future<void> flipCamera() async {}

  @override
  void raiseHand(bool raised) {}

  @override
  Future<void> join({bool audio = true, bool camera = false}) async {
    joins++;
    _become(const MeetingState(phase: Phase.connecting));
  }

  @override
  void leave() => _become(const MeetingState(phase: Phase.left, leftReason: LeftReason.left));

  @override
  Future<void> setEnabled(MediaKind kind, bool on) async {}

  @override
  void networkChanged() {}

  @override
  void show(List<ViewTile> tiles) {}

  @override
  void setVisible(bool visible) {}

  @override
  RemoteVideo? stream(String participantId, MediaKind kind) => null;
}

void main() {
  testWidgets('goes into the meeting on opening, and offers to get back in after leaving', (tester) async {
    final client = FakeClient();
    await tester.pumpWidget(MaterialApp(home: DemoHome(client, languageCode: 'en')));
    await tester.pump();
    expect(find.byType(NexoraMeetingScreen), findsOneWidget);
    expect(client.joins, 1);

    await tester.tap(find.byTooltip('Leave'));
    await tester.pumpAndSettle();
    expect(find.byType(NexoraMeetingScreen), findsNothing);

    await tester.tap(find.text('Join'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(NexoraMeetingScreen), findsOneWidget);
    expect(client.joins, 2);
  });
}
