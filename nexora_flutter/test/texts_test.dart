// Every text, in both languages.
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora_flutter/src/texts.dart';

List<String> every(Texts t) => [
      t.connecting,
      t.reconnecting,
      t.waiting,
      t.recording,
      t.recordingInterrupted,
      t.mute,
      t.unmute,
      t.leave,
      t.noPermission,
      t.micDenied,
      t.micMissing,
      t.micFailed,
      t.badToken,
      t.unreachable,
      t.roomFull,
      t.sharing('Ana'),
      t.cameraOn,
      t.cameraOff,
      t.flip,
      t.raiseHand,
      t.lowerHand,
      t.you,
      t.cameraNeedsFloor,
      t.cameraNotAllowed,
      t.cameraDenied,
      t.cameraMissing,
      t.cameraFailed,
    ];

const english = [
  'Connecting…',
  'Reconnecting…',
  'Waiting for others',
  'Recording',
  'Recording interrupted',
  'Mute',
  'Unmute',
  'Leave',
  'You are not allowed to speak',
  'The phone does not allow the microphone',
  'No microphone found',
  'Could not send the microphone',
  'The meeting link is not valid or has expired',
  'Could not connect',
  'The meeting is full',
  'Ana is sharing their screen',
  'Turn camera on',
  'Turn camera off',
  'Flip camera',
  'Raise hand',
  'Lower hand',
  'You',
  'Raise your hand: the host gives you the floor to turn your camera on',
  'This meeting does not allow cameras',
  'The phone does not allow the camera',
  'No camera found',
  'Could not send the camera',
];

void main() {
  test('in Spanish', () {
    expect(every(const Texts.of('es')), [
      'Conectando…',
      'Reconectando…',
      'Esperando a los demás',
      'Grabando',
      'Grabación interrumpida',
      'Silenciar',
      'Abrir micrófono',
      'Salir',
      'No tienes permiso para hablar',
      'El teléfono no permite usar el micrófono',
      'No hay micrófono',
      'No se pudo enviar el micrófono',
      'El enlace de la reunión no es válido o venció',
      'No se pudo conectar',
      'La reunión está llena',
      'Ana comparte su pantalla',
      'Encender cámara',
      'Apagar cámara',
      'Girar cámara',
      'Levantar la mano',
      'Bajar la mano',
      'Tú',
      'Levanta la mano: el anfitrión te da la palabra para encender la cámara',
      'Esta reunión no permite cámaras',
      'El teléfono no permite usar la cámara',
      'No hay cámara',
      'No se pudo enviar la cámara',
    ]);
  });

  test('in English, also for any other language', () {
    expect(every(const Texts.of('en')), english);
    expect(every(const Texts.of('fr')), english);
  });
}
