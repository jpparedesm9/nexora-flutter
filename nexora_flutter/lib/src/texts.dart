// Every text of the meeting screen, in Spanish and in English.

class Texts {
  /// Spanish for a phone in Spanish; English otherwise.
  const Texts.of(this.languageCode);

  final String languageCode;

  String _pick(String es, String en) => languageCode == 'es' ? es : en;

  String get connecting => _pick('Conectando…', 'Connecting…');
  String get reconnecting => _pick('Reconectando…', 'Reconnecting…');
  String get waiting => _pick('Esperando a los demás', 'Waiting for others');
  String get recording => _pick('Grabando', 'Recording');
  String get recordingInterrupted => _pick('Grabación interrumpida', 'Recording interrupted');
  String get mute => _pick('Silenciar', 'Mute');
  String get unmute => _pick('Abrir micrófono', 'Unmute');
  String get leave => _pick('Salir', 'Leave');
  String get noPermission => _pick('No tienes permiso para hablar', 'You are not allowed to speak');
  String get micDenied => _pick('El teléfono no permite usar el micrófono', 'The phone does not allow the microphone');
  String get micMissing => _pick('No hay micrófono', 'No microphone found');
  String get micFailed => _pick('No se pudo enviar el micrófono', 'Could not send the microphone');
  String get badToken =>
      _pick('El enlace de la reunión no es válido o venció', 'The meeting link is not valid or has expired');
  String get unreachable => _pick('No se pudo conectar', 'Could not connect');
  String get roomFull => _pick('La reunión está llena', 'The meeting is full');
  String get cameraOn => _pick('Encender cámara', 'Turn camera on');
  String get cameraOff => _pick('Apagar cámara', 'Turn camera off');
  String get flip => _pick('Girar cámara', 'Flip camera');
  String get raiseHand => _pick('Levantar la mano', 'Raise hand');
  String get lowerHand => _pick('Bajar la mano', 'Lower hand');
  String get you => _pick('Tú', 'You');
  String get cameraNeedsFloor => _pick(
        'Levanta la mano: el anfitrión te da la palabra para encender la cámara',
        'Raise your hand: the host gives you the floor to turn your camera on',
      );
  String get cameraNotAllowed => _pick('Esta reunión no permite cámaras', 'This meeting does not allow cameras');
  String get cameraDenied => _pick('El teléfono no permite usar la cámara', 'The phone does not allow the camera');
  String get cameraMissing => _pick('No hay cámara', 'No camera found');
  String get cameraFailed => _pick('No se pudo enviar la cámara', 'Could not send the camera');
  String sharing(String name) => _pick('$name comparte su pantalla', '$name is sharing their screen');
}
