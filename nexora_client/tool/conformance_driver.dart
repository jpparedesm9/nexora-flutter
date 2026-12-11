// The Dart client as a driver of the Nexora conformance examiner: the real client, with the real WebSocket and health
// check, and the fake connections, microphone and camera of its tests (the fake SFU only reads the mids of an
// SDP).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:nexora_client/io.dart' show ioProbe, openIoSocket;
import 'package:nexora_client/nexora_client.dart';

import '../test/fakes.dart';

NexoraClient? client;

/// What the fake microphone hears.
bool speaking = false;

class Meter implements LevelMeter {
  @override
  double level() => speaking ? 0.5 : 0;

  @override
  void close() {}
}

NexoraPorts ports() {
  final peers = FakePeers(autoConnect: true);
  var microphones = 0;
  var cameras = 0;
  return NexoraPorts(
    openSocket: openIoSocket,
    probe: ioProbe,
    createPeerConnection: peers.create,
    openMicrophone: () async => FakeMicrophone(++microphones),
    openCamera: (facing) async => FakeCamera(++cameras, facing),
    createMeter: (_) => Meter(),
  );
}

Map<String, Object?> stateOf() {
  final s = client?.state ?? MeetingState.initial;
  return {
    'phase': s.phase.name,
    'leftReason': s.leftReason?.name,
    'selfId': s.self?.participantId,
    'participants': [
      for (final p in s.participants) {'participantId': p.participantId, 'name': p.name},
    ],
    'tracks': [
      for (final t in s.tracks)
        {'trackId': t.trackId, 'participantId': t.participantId, 'kind': t.kind.name, 'muted': t.muted},
    ],
    'hands': s.hands,
    'speakers': s.speakers,
    'chat': [
      for (final c in s.chat) {'participantId': c.participantId, 'text': c.text},
    ],
    'suspensionClosesAt': s.suspensionClosesAt,
    'local': {'audio': s.local.audio, 'camera': s.local.camera, 'screen': s.local.screen},
  };
}

NexoraClient inRoom() => client ?? (throw StateError('todavía no se ha entrado a una sala'));

Future<Object?> run(String command, Map<String, dynamic> args) async {
  switch (command) {
    case 'join':
      client?.leave();
      speaking = false;
      final joining = client = createNexoraClientWithPorts(
        server: args['server'] as String,
        token: args['token'] as String,
        ports: ports(),
      );
      await joining.join(audio: args['audio'] == true, camera: args['camera'] == true);
      return stateOf();
    case 'state':
      return stateOf();
    case 'speak':
      speaking = args['on'] == true;
      return null;
    case 'setEnabled':
      await inRoom().setEnabled(MediaKind.values.byName(args['kind'] as String), args['on'] == true);
      return null;
    case 'raiseHand':
      inRoom().raiseHand(args['raised'] == true);
      return null;
    case 'show':
      inRoom().show([
        for (final tile in (args['tiles'] as List).cast<Map<String, dynamic>>())
          ViewTile(
            participantId: tile['participantId'] as String,
            kind: MediaKind.values.byName(tile['kind'] as String),
            width: (tile['width'] as num).toDouble(),
            height: (tile['height'] as num).toDouble(),
          ),
      ]);
      return null;
    case 'leave':
      inRoom().leave();
      return null;
    default:
      throw StateError('orden desconocida: $command');
  }
}

void say(Map<String, Object?> message) => stdout.writeln(jsonEncode(message));

Future<void> handle(String line) async {
  final order = jsonDecode(line) as Map<String, dynamic>;
  final id = order['id'];
  final command = order['cmd'] as String;
  if (command == 'quit') {
    client?.leave();
    say({'id': id, 'ok': true, 'result': null});
    // A moment for the goodbye to leave.
    Timer(const Duration(milliseconds: 100), () => exit(0));
    return;
  }
  try {
    final result = await run(command, order['args'] as Map<String, dynamic>? ?? const {});
    say({'id': id, 'ok': true, 'result': result});
  } catch (error) {
    say({'id': id, 'ok': false, 'error': '$error'});
  }
}

void main() {
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) => unawaited(handle(line)),
        onDone: () => exit(0), // the examiner is gone
      );
  say({
    'hello': {
      'name': 'dart',
      'protocol': 'nexora.v1',
      'supports': ['audio', 'speaking', 'hand', 'camera'],
    },
  });
}
